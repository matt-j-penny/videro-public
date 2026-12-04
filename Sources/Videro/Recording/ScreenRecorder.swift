import AVFoundation
import ScreenCaptureKit

enum ScreenRecorderError: LocalizedError {
    case invalidContentSize
    case unsupportedVideoSettings
    case noFramesCaptured
    case alreadyFinished

    var errorDescription: String? {
        switch self {
        case .invalidContentSize: "The selected content has no visible area to record."
        case .unsupportedVideoSettings: "This Mac can't encode a recording at the selected size."
        case .noFramesCaptured: "The recording stopped before any frames were captured."
        case .alreadyFinished: "The recording has already finished."
        }
    }
}

struct ScreenRecordingVideoSize: Equatable, Sendable {
    let width: Int
    let height: Int

    /// HEVC requires even dimensions.
    init?(pointSize: CGSize, pixelScale: CGFloat) {
        let width = pointSize.width * pixelScale
        let height = pointSize.height * pixelScale
        guard width.isFinite, height.isFinite, width >= 2, height >= 2,
              width <= CGFloat(Self.maximumDimension), height <= CGFloat(Self.maximumDimension) else { return nil }
        self.width = Int(width) / 2 * 2
        self.height = Int(height) / 2 * 2
    }

    static let maximumDimension = 16_384
}

/// SCContentFilter is immutable once created, so it can cross isolation domains.
struct ScreenRecordingSource: @unchecked Sendable {
    enum Content: Sendable {
        case display(CGDirectDisplayID)
        case window(application: String?, title: String?)
        case other
    }

    let filter: SCContentFilter
    let content: Content
    let size: ScreenRecordingVideoSize?
    /// The recorded area in global top-left screen points, for placing clicks; nil when it isn't one display or window.
    let frame: CGRect?

    init(filter: SCContentFilter) {
        self.filter = filter
        size = ScreenRecordingVideoSize(pointSize: filter.contentRect.size, pixelScale: CGFloat(filter.pointPixelScale))
        if filter.style == .window, let window = filter.includedWindows.first {
            content = .window(application: window.owningApplication?.applicationName, title: window.title)
            // ponytail: the window's frame when chosen; track window moves if recordings of moved windows need it.
            frame = window.frame
        } else if filter.style == .display, let display = filter.includedDisplays.first {
            content = .display(display.displayID)
            frame = CGDisplayBounds(display.displayID)
        } else {
            content = .other
            frame = nil
        }
    }
}

/// Where one recording writes its files. Every file shares the screen movie's first frame as time zero.
struct ScreenRecordingFiles: Sendable {
    let directory: URL
    let screen: URL
    let camera: URL
    let systemAudio: URL
    let microphone: URL

    init(directory: URL) {
        self.directory = directory
        screen = directory.appendingPathComponent("screen.mov")
        camera = directory.appendingPathComponent("camera.mov")
        systemAudio = directory.appendingPathComponent("system-audio.m4a")
        microphone = directory.appendingPathComponent("microphone.m4a")
    }
}

struct ScreenRecordingAudioOptions: Equatable, Sendable {
    var capturesSystemAudio = false
    var microphoneID: String?
}

enum ScreenRecorderInterruption: Sendable {
    case sourceUnavailable
    case writerFailed
}

/// Host-clock capture bounds of a finished screen movie, pauses included, and which audio files hold samples.
struct ScreenRecordingResult: Sendable {
    let startTime: CMTime
    let endTime: CMTime
    /// The movie's writer failed, so the file holds only what was written before that.
    let wasCutShort: Bool
    let wroteSystemAudio: Bool
    let wroteMicrophone: Bool
    let clicks: [RecordedClick]
}

/// Captures one display or window, with optional audio, to files. Samples arrive on `queue`, which is also the actor's executor.
actor ScreenRecorder {
    static let framesPerSecond: Int32 = 60
    // ponytail: fixed bits-per-pixel target; expose as a quality setting if files prove too large or too soft.
    static let bitsPerPixel = 0.05

    static func bitsPerSecond(for size: ScreenRecordingVideoSize) -> Int {
        Int(Double(size.width) * Double(size.height) * Double(framesPerSecond) * bitsPerPixel)
    }

    private let queue = DispatchSerialQueue(label: "com.videro.recording.screen", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let files: ScreenRecordingFiles
    private let size: ScreenRecordingVideoSize
    private let audio: ScreenRecordingAudioOptions
    private let onFirstFrame: @Sendable (CMTime) -> Void
    private let onInterruption: @Sendable (ScreenRecorderInterruption) -> Void
    private var stream: SCStream?
    private var streamOutput: StreamOutput?
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var systemAudioWriter: RecordingAudioWriter?
    private var microphoneWriter: RecordingAudioWriter?
    private var startTime = CMTime.invalid
    private var latestFrameTime = CMTime.invalid
    private var pauses = RecordingPauseTimeline()
    private var frameHeldDuringPause: CMSampleBuffer?
    private var latestAcceptedCaptureTime = CMTime.invalid
    private var latestWrittenFrameTime = CMTime.invalid
    private var isFinished = false
    private var reportedWriterFailure = false
    private var recordedFrame: CGRect?
    private var clicks: [RecordedClick] = []

    init(
        files: ScreenRecordingFiles,
        size: ScreenRecordingVideoSize,
        audio: ScreenRecordingAudioOptions,
        onFirstFrame: @escaping @Sendable (CMTime) -> Void,
        onInterruption: @escaping @Sendable (ScreenRecorderInterruption) -> Void
    ) {
        self.files = files
        self.size = size
        self.audio = audio
        self.onFirstFrame = onFirstFrame
        self.onInterruption = onInterruption
    }

    func start(source: ScreenRecordingSource) async throws {
        recordedFrame = source.frame
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: size.width,
            AVVideoHeightKey: size.height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Self.bitsPerSecond(for: size),
            ],
        ]
        let writer = try AVAssetWriter(outputURL: files.screen, fileType: .mov)
        writer.movieFragmentInterval = RecordingAudioWriter.fragmentInterval
        guard writer.canApply(outputSettings: videoSettings, forMediaType: .video) else {
            throw ScreenRecorderError.unsupportedVideoSettings
        }
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true
        writer.add(videoInput)
        guard writer.startWriting() else {
            throw writer.error ?? ScreenRecorderError.unsupportedVideoSettings
        }

        let configuration = SCStreamConfiguration()
        configuration.width = size.width
        configuration.height = size.height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: Self.framesPerSecond)
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.colorSpaceName = CGColorSpace.sRGB
        // Without this a window whose backing scale differs from the reported one is drawn in a corner of the frame.
        configuration.scalesToFit = true
        configuration.captureResolution = .best
        configuration.showsCursor = true
        configuration.queueDepth = 6
        configuration.capturesAudio = audio.capturesSystemAudio
        configuration.sampleRate = RecordingAudioWriter.sampleRate
        configuration.channelCount = RecordingAudioWriter.channelCount
        if let microphoneID = audio.microphoneID {
            configuration.captureMicrophone = true
            configuration.microphoneCaptureDeviceID = microphoneID
        }

        let streamOutput = StreamOutput(recorder: self)
        let stream = SCStream(filter: source.filter, configuration: configuration, delegate: streamOutput)
        try stream.addStreamOutput(streamOutput, type: .screen, sampleHandlerQueue: queue)
        if audio.capturesSystemAudio {
            systemAudioWriter = try RecordingAudioWriter(url: files.systemAudio)
            try stream.addStreamOutput(streamOutput, type: .audio, sampleHandlerQueue: queue)
        }
        if audio.microphoneID != nil {
            microphoneWriter = try RecordingAudioWriter(url: files.microphone)
            try stream.addStreamOutput(streamOutput, type: .microphone, sampleHandlerQueue: queue)
        }

        self.writer = writer
        self.videoInput = videoInput
        self.stream = stream
        self.streamOutput = streamOutput
        do {
            try await stream.startCapture()
        } catch {
            await discard()
            throw error
        }
    }

    /// Keeps a click that landed inside the recorded area while recording, on the movie's own clock.
    func noteClick(atHostTime time: CMTime, location: CGPoint, button: RecordedClick.Button, count: Int) {
        guard !isFinished, startTime.isValid, time.isValid, time >= startTime, let recordedFrame,
              let adjusted = pauses.adjusted(time, origin: startTime),
              let point = RecordedClick.normalized(location, in: recordedFrame) else { return }
        clicks.append(RecordedClick(
            seconds: (adjusted - startTime).seconds, x: point.x, y: point.y, button: button, count: count
        ))
    }

    /// The request can land after later samples were written, so the pause begins no earlier than the newest of them.
    func pause(atHostTime time: CMTime) {
        pauses.pause(at: latestAcceptedCaptureTime.isValid ? max(time, latestAcceptedCaptureTime) : time)
    }

    func resume(atHostTime time: CMTime) {
        pauses.resume(at: time)
        // A screen that changed while paused but is static afterwards would otherwise keep showing the pre-pause frame.
        if let held = frameHeldDuringPause, startTime.isValid,
           let adjusted = pauses.adjusted(time, origin: startTime), let frame = held.retimed(to: adjusted) {
            write(frame, at: adjusted)
        }
        frameHeldDuringPause = nil
    }

    /// Stops capture and finalizes the files. Throws when no screen frames were written.
    func finish() async throws -> ScreenRecordingResult {
        guard !isFinished, let writer, let videoInput else { throw ScreenRecorderError.alreadyFinished }
        isFinished = true
        try? await stream?.stopCapture()
        stream = nil
        streamOutput = nil
        guard startTime.isValid else {
            cancelWriters()
            throw ScreenRecorderError.noFramesCaptured
        }
        let endTime = pauses.adjustedClamped(latestFrameTime, origin: startTime)
        if writer.status == .writing {
            writer.endSession(atSourceTime: endTime)
            videoInput.markAsFinished()
            await writer.finishWriting()
        }
        let wasCutShort = writer.status != .completed
        if wasCutShort {
            let error = writer.error ?? ScreenRecorderError.noFramesCaptured
            Log.recording.error("screen writer failed: \(Log.detail(error))")
            guard await RecordingTakeStore.isReadableMedia(at: files.screen) else {
                cancelWriters()
                throw error
            }
        }
        let wroteSystemAudio = await systemAudioWriter?.finish(at: endTime) ?? false
        let wroteMicrophone = await microphoneWriter?.finish(at: endTime) ?? false
        return ScreenRecordingResult(
            startTime: startTime,
            endTime: latestFrameTime,
            wasCutShort: wasCutShort,
            wroteSystemAudio: wroteSystemAudio,
            wroteMicrophone: wroteMicrophone,
            clicks: clicks.sorted { $0.seconds < $1.seconds }
        )
    }

    func discard() async {
        guard !isFinished else { return }
        isFinished = true
        try? await stream?.stopCapture()
        stream = nil
        streamOutput = nil
        cancelWriters()
    }

    private func cancelWriters() {
        writer?.cancelWriting()
        systemAudioWriter?.cancel()
        microphoneWriter?.cancel()
        try? FileManager.default.removeItem(at: files.screen)
    }

    fileprivate func append(_ sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !isFinished else { return }
        switch type {
        case .screen: appendFrame(sampleBuffer)
        case .audio: appendAudio(sampleBuffer, to: systemAudioWriter)
        case .microphone: appendAudio(sampleBuffer, to: microphoneWriter)
        @unknown default: break
        }
    }

    private func appendAudio(_ sampleBuffer: CMSampleBuffer, to audioWriter: RecordingAudioWriter?) {
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard let audioWriter, startTime.isValid, let buffer = unpaused(sampleBuffer, at: time) else { return }
        if audioWriter.append(buffer) {
            noteAccepted(captureTime: time + CMSampleBufferGetDuration(sampleBuffer))
        }
    }

    private func noteAccepted(captureTime: CMTime) {
        guard captureTime.isValid else { return }
        latestAcceptedCaptureTime = latestAcceptedCaptureTime.isValid ? max(latestAcceptedCaptureTime, captureTime) : captureTime
    }

    /// A frame that isn't later than the last one written would make the writer fail, so it is skipped.
    @discardableResult
    private func write(_ frame: CMSampleBuffer, at time: CMTime) -> Bool {
        guard let videoInput, writer?.status == .writing, videoInput.isReadyForMoreMediaData,
              !latestWrittenFrameTime.isValid || time > latestWrittenFrameTime,
              videoInput.append(frame) else { return false }
        latestWrittenFrameTime = time
        return true
    }

    /// The buffer moved onto the recording's pause-free clock, or `nil` while paused.
    private func unpaused(_ sampleBuffer: CMSampleBuffer, at time: CMTime) -> CMSampleBuffer? {
        guard let adjusted = pauses.adjusted(time, origin: startTime) else { return nil }
        return adjusted == time ? sampleBuffer : sampleBuffer.retimed(to: adjusted)
    }

    private func appendUnpausedFrame(_ sampleBuffer: CMSampleBuffer, at time: CMTime) {
        guard let adjusted = pauses.adjusted(time, origin: startTime) else {
            frameHeldDuringPause = sampleBuffer
            return
        }
        guard let frame = adjusted == time ? sampleBuffer : sampleBuffer.retimed(to: adjusted) else { return }
        if write(frame, at: adjusted) {
            noteAccepted(captureTime: time)
        }
    }

    private func appendFrame(_ sampleBuffer: CMSampleBuffer) {
        guard let writer else { return }
        if writer.status == .failed, !reportedWriterFailure {
            reportedWriterFailure = true
            onInterruption(.writerFailed)
        }
        guard writer.status == .writing, let status = Self.frameStatus(of: sampleBuffer) else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard time.isValid else { return }
        if status == .complete {
            if !startTime.isValid {
                writer.startSession(atSourceTime: time)
                systemAudioWriter?.start(at: time)
                microphoneWriter?.start(at: time)
                startTime = time
                onFirstFrame(time)
            }
            appendUnpausedFrame(sampleBuffer, at: time)
        }
        // Idle frames carry no pixels but still advance the clock, so a static screen keeps its duration.
        if startTime.isValid, status == .complete || status == .idle {
            latestFrameTime = time
        }
    }

    fileprivate func streamStopped() {
        guard !isFinished else { return }
        onInterruption(.sourceUnavailable)
    }

    private static func frameStatus(of sampleBuffer: CMSampleBuffer) -> SCFrameStatus? {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let rawStatus = attachments.first?[.status] as? Int else { return nil }
        return SCFrameStatus(rawValue: rawStatus)
    }
}

private final class StreamOutput: NSObject, SCStreamOutput, SCStreamDelegate {
    private let recorder: ScreenRecorder

    init(recorder: ScreenRecorder) {
        self.recorder = recorder
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        // ScreenCaptureKit hands over each buffer on the recorder's own queue and keeps no reference to it.
        nonisolated(unsafe) let sampleBuffer = sampleBuffer
        recorder.assumeIsolated { $0.append(sampleBuffer, of: type) }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        Log.recording.error("screen capture stream stopped: \(error.localizedDescription)")
        let recorder = recorder
        Task { await recorder.streamStopped() }
    }
}
