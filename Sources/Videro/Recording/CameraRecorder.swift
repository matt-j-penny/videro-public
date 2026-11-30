import AVFoundation

enum CameraRecorderError: LocalizedError {
    case deviceUnavailable
    case microphoneUnavailable
    case cannotConfigureSession

    var errorDescription: String? {
        switch self {
        case .deviceUnavailable: "The selected camera is not connected."
        case .microphoneUnavailable: "The selected microphone is not connected."
        case .cannotConfigureSession: "The selected camera can't be used for recording."
        }
    }
}

/// AVCaptureSession may be configured and started from a background queue while a layer displays it.
struct SharedCaptureSession: @unchecked Sendable {
    let session = AVCaptureSession()
}

struct CameraResolution: Hashable, Sendable {
    let width: Int
    let height: Int
}

/// The camera resolutions offered for recording. A camera that lacks the chosen one falls back to the next lower.
enum CameraQuality: String, CaseIterable, Identifiable, Sendable {
    case p720 = "720p"
    case p1080 = "1080p"
    case p1440 = "1440p"
    case p2160 = "4K"

    static let standard = CameraQuality.p1080

    var id: String { rawValue }

    var resolution: CameraResolution {
        switch self {
        case .p720: CameraResolution(width: 1280, height: 720)
        case .p1080: CameraResolution(width: 1920, height: 1080)
        case .p1440: CameraResolution(width: 2560, height: 1440)
        case .p2160: CameraResolution(width: 3840, height: 2160)
        }
    }

    /// This quality's resolution, then each lower one, in the order a camera should be asked for them.
    var preferredResolutions: [CameraResolution] {
        Self.allCases.filter { $0.resolution.height <= resolution.height }
            .sorted { $0.resolution.height > $1.resolution.height }
            .map(\.resolution)
    }

    /// The qualities a camera offering `available` can record, lowest first.
    static func supported(by available: [CameraResolution]) -> [CameraQuality] {
        allCases.filter { available.contains($0.resolution) }
    }

    /// The quality a camera offering `available` records at: this one, or the next lower it supports.
    func effective(for available: [CameraResolution]) -> CameraQuality? {
        Self.supported(by: available).last { $0.resolution.height <= resolution.height }
    }
}

struct CameraRecordingResult: Sendable {
    let wroteCamera: Bool
    let wroteMicrophone: Bool
}

/// Records one camera to a movie. Alongside a screen recording its time zero is the screen's first frame; on its own it
/// starts at its first frame and records the microphone itself.
actor CameraRecorder {
    struct Microphone: Sendable {
        let deviceID: String
        let outputURL: URL
    }

    static let framesPerSecond = 30.0
    static let maximumFrameLatency = 1.0
    // ponytail: fixed bits-per-pixel target, same knob as the screen recorder.
    static let bitsPerPixel = 0.1

    static func bitsPerSecond(for resolution: CameraResolution) -> Int {
        Int(Double(resolution.width) * Double(resolution.height) * framesPerSecond * bitsPerPixel)
    }

    private let queue = DispatchSerialQueue(label: "com.videro.recording.camera", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let capture = SharedCaptureSession()
    /// The floating preview shows these frames instead of attaching to the session, which stalls some USB cameras.
    nonisolated let preview = CameraFrameFeed()

    private let deviceID: String
    private let preferredResolutions: [CameraResolution]
    private let outputURL: URL
    private let microphone: Microphone?
    private let isStandalone: Bool
    private let onInterruption: @Sendable () -> Void
    private var observers: [any NSObjectProtocol] = []
    /// Set when the camera stops by itself; the movie then ends there instead of at the take's end.
    private var captureCutShortAt: CMTime?
    private var cameraOutput: CameraOutput?
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioWriter: RecordingAudioWriter?
    private var startTime = CMTime.invalid
    private var hasFrames = false
    private var pauses = RecordingPauseTimeline()
    private var latestCaptureTime = CMTime.invalid
    private var latestAcceptedCaptureTime = CMTime.invalid
    private var latestWrittenFrameTime = CMTime.invalid
    private var firstAudioTime = CMTime.invalid
    private var audioBeforeStart = 0
    private var audioOutsideTake = 0
    private var isFinished = false

    /// Pass `standaloneMicrophone` only when no screen recorder is capturing audio; it also makes this recorder own the clock.
    init(
        deviceID: String,
        preferredResolutions: [CameraResolution],
        outputURL: URL,
        isStandalone: Bool,
        standaloneMicrophone: Microphone?,
        onInterruption: @escaping @Sendable () -> Void
    ) {
        self.onInterruption = onInterruption
        self.deviceID = deviceID
        self.preferredResolutions = preferredResolutions
        self.outputURL = outputURL
        self.isStandalone = isStandalone
        microphone = isStandalone ? standaloneMicrophone : nil
    }

    /// Starts the camera so frames are already flowing when recording begins.
    func prepare() throws {
        guard let device = AVCaptureDevice(uniqueID: deviceID) else { throw CameraRecorderError.deviceUnavailable }
        let session = capture.session
        let cameraOutput = CameraOutput(recorder: self)
        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(cameraOutput, queue: queue)

        session.beginConfiguration()
        do {
            guard session.canAddInput(input), session.canAddOutput(output) else {
                throw CameraRecorderError.cannotConfigureSession
            }
            session.addInput(input)
            session.addOutput(output)
            if let microphone {
                guard let microphoneDevice = AVCaptureDevice(uniqueID: microphone.deviceID) else {
                    throw CameraRecorderError.microphoneUnavailable
                }
                let microphoneInput = try AVCaptureDeviceInput(device: microphoneDevice)
                let audioOutput = AVCaptureAudioDataOutput()
                audioOutput.audioSettings = RecordingAudioWriter.captureSettings
                audioOutput.setSampleBufferDelegate(cameraOutput, queue: queue)
                guard session.canAddInput(microphoneInput), session.canAddOutput(audioOutput) else {
                    throw CameraRecorderError.cannotConfigureSession
                }
                session.addInput(microphoneInput)
                session.addOutput(audioOutput)
                audioWriter = try RecordingAudioWriter(url: microphone.outputURL)
            }
        } catch {
            session.commitConfiguration()
            throw error
        }

        // macOS replaces a chosen format with the session preset unless the device stays locked until the session runs.
        let format = preferredResolutions.lazy.compactMap { Self.format(of: device, matching: $0) }.first
        if let format {
            try device.lockForConfiguration()
            device.activeFormat = format
        }
        session.commitConfiguration()
        session.startRunning()
        if format != nil { device.unlockForConfiguration() }
        guard session.isRunning else { throw CameraRecorderError.cannotConfigureSession }
        self.cameraOutput = cameraOutput
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: device, queue: nil) { [weak self] _ in
                Task { await self?.captureInterrupted() }
            },
            center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { [weak self] _ in
                Task { await self?.captureInterrupted() }
            },
        ]
    }

    private func captureInterrupted() {
        guard !isFinished, captureCutShortAt == nil else { return }
        captureCutShortAt = latestCaptureTime
        Log.recording.error("camera capture stopped unexpectedly")
        onInterruption()
    }

    func begin(atHostTime time: CMTime) {
        guard !isFinished, !isStandalone, !startTime.isValid else { return }
        startTime = sessionTime(fromHostTime: time)
    }

    /// The request can land after later samples were written, so the pause begins no earlier than the newest of them.
    func pause(atHostTime time: CMTime) {
        let time = sessionTime(fromHostTime: time)
        pauses.pause(at: latestAcceptedCaptureTime.isValid ? max(time, latestAcceptedCaptureTime) : time)
    }

    func resume(atHostTime time: CMTime) {
        pauses.resume(at: sessionTime(fromHostTime: time))
    }

    /// Finalizes the files. `time` is the screen recording's end; without one the camera ends at its last captured sample.
    func finish(atHostTime time: CMTime?) async -> CameraRecordingResult {
        guard !isFinished else { return CameraRecordingResult(wroteCamera: false, wroteMicrophone: false) }
        isFinished = true
        let captureEnd = captureCutShortAt ?? time.map(sessionTime(fromHostTime:)) ?? latestCaptureTime
        stopSession()
        guard let writer, let videoInput, hasFrames, captureEnd.isValid else {
            cancelWriters()
            return CameraRecordingResult(wroteCamera: false, wroteMicrophone: false)
        }
        let endTime = pauses.adjustedClamped(captureEnd, origin: startTime)
        if writer.status == .writing {
            writer.endSession(atSourceTime: endTime)
            videoInput.markAsFinished()
            await writer.finishWriting()
        }
        if audioWriter != nil {
            Log.recording.notice(
                "camera take start=\(startTime.seconds)s end=\(endTime.seconds)s firstAudio=\(firstAudioTime.seconds)s audioBeforeStart=\(audioBeforeStart) audioInPause=\(audioOutsideTake)"
            )
        }
        let wroteMicrophone = await audioWriter?.finish(at: endTime) ?? false
        if writer.status != .completed {
            Log.recording.error("camera writer failed: \(writer.error?.localizedDescription ?? "unknown")")
            guard await RecordingTakeStore.isReadableMedia(at: outputURL) else {
                try? FileManager.default.removeItem(at: outputURL)
                return CameraRecordingResult(wroteCamera: false, wroteMicrophone: wroteMicrophone)
            }
        }
        return CameraRecordingResult(wroteCamera: true, wroteMicrophone: wroteMicrophone)
    }

    func discard() {
        guard !isFinished else { return }
        isFinished = true
        stopSession()
        cancelWriters()
    }

    private func stopSession() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        capture.session.stopRunning()
        cameraOutput = nil
    }

    private func cancelWriters() {
        if writer?.status == .writing { writer?.cancelWriting() }
        audioWriter?.cancel()
        try? FileManager.default.removeItem(at: outputURL)
    }

    // ponytail: converted once per boundary; retime every frame if a camera clock is found to drift from the host clock.
    private func sessionTime(fromHostTime time: CMTime) -> CMTime {
        guard let clock = capture.session.synchronizationClock else { return time }
        return CMSyncConvertTime(time, from: CMClockGetHostTimeClock(), to: clock)
    }

    fileprivate func append(_ sampleBuffer: CMSampleBuffer, isAudio: Bool) {
        guard !isFinished else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard time.isValid else { return }
        if isAudio {
            appendAudio(sampleBuffer, at: time)
        } else {
            preview.show(sampleBuffer)
            appendFrame(sampleBuffer, at: time)
        }
    }

    private func appendAudio(_ sampleBuffer: CMSampleBuffer, at time: CMTime) {
        guard let audioWriter else { return }
        if !firstAudioTime.isValid { firstAudioTime = time }
        guard startTime.isValid else {
            audioBeforeStart += 1
            return
        }
        guard let adjusted = pauses.adjusted(time, origin: startTime),
              let buffer = adjusted == time ? sampleBuffer : sampleBuffer.retimed(to: adjusted) else {
            audioOutsideTake += 1
            return
        }
        let end = time + CMSampleBufferGetDuration(sampleBuffer)
        latestCaptureTime = latestCaptureTime.isValid ? max(latestCaptureTime, end) : end
        if audioWriter.append(buffer) {
            noteAccepted(captureTime: end)
        }
    }

    private func appendFrame(_ sampleBuffer: CMSampleBuffer, at time: CMTime) {
        if isStandalone, !startTime.isValid {
            // Some USB cameras stamp their first frames near zero; starting there would stretch the movie across the uptime.
            let now = capture.session.synchronizationClock.map(CMClockGetTime) ?? CMClockGetTime(CMClockGetHostTimeClock())
            guard abs((now - time).seconds) < Self.maximumFrameLatency else { return }
            startTime = time
            audioWriter?.start(at: time)
        }
        guard startTime.isValid, time >= startTime else { return }
        latestCaptureTime = latestCaptureTime.isValid ? max(latestCaptureTime, time) : time
        guard let adjusted = pauses.adjusted(time, origin: startTime),
              let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        if writer == nil {
            do {
                try startWriter(width: CVPixelBufferGetWidth(imageBuffer), height: CVPixelBufferGetHeight(imageBuffer))
            } catch {
                Log.recording.error("camera writer could not start: \(error.localizedDescription)")
                isFinished = true
                stopSession()
                return
            }
        }
        guard let writer, let videoInput, writer.status == .writing, videoInput.isReadyForMoreMediaData else { return }
        // The first frame is moved back to time zero so the movie never opens with a gap.
        let presentationTime = hasFrames ? adjusted : startTime
        // A frame that isn't later than the last one written would make the writer fail, so it is skipped.
        guard !latestWrittenFrameTime.isValid || presentationTime > latestWrittenFrameTime,
              let frame = presentationTime == time ? sampleBuffer : sampleBuffer.retimed(to: presentationTime) else { return }
        if videoInput.append(frame) {
            hasFrames = true
            latestWrittenFrameTime = presentationTime
            noteAccepted(captureTime: time)
        }
    }

    private func noteAccepted(captureTime: CMTime) {
        latestAcceptedCaptureTime = latestAcceptedCaptureTime.isValid ? max(latestAcceptedCaptureTime, captureTime) : captureTime
    }

    private func startWriter(width: Int, height: Int) throws {
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Self.bitsPerSecond(for: CameraResolution(width: width, height: height)),
            ],
        ]
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
        writer.movieFragmentInterval = RecordingAudioWriter.fragmentInterval
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw CameraRecorderError.cannotConfigureSession
        }
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        videoInput.expectsMediaDataInRealTime = true
        writer.add(videoInput)
        guard writer.startWriting() else { throw writer.error ?? CameraRecorderError.cannotConfigureSession }
        writer.startSession(atSourceTime: startTime)
        self.writer = writer
        self.videoInput = videoInput
    }

    private static func format(of device: AVCaptureDevice, matching resolution: CameraResolution) -> AVCaptureDevice.Format? {
        device.formats
            .filter { CameraResolution(format: $0) == resolution }
            .max { $0.maximumFrameRate < $1.maximumFrameRate }
    }
}

private final class CameraOutput: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    private let recorder: CameraRecorder

    init(recorder: CameraRecorder) {
        self.recorder = recorder
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let isAudio = output is AVCaptureAudioDataOutput
        // AVFoundation hands over each buffer on the recorder's own queue and keeps no reference to it.
        nonisolated(unsafe) let sampleBuffer = sampleBuffer
        recorder.assumeIsolated { $0.append(sampleBuffer, isAudio: isAudio) }
    }
}

private extension AVCaptureDevice.Format {
    var maximumFrameRate: Double {
        videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
    }
}

private extension CameraResolution {
    init(format: AVCaptureDevice.Format) {
        let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        self.init(width: Int(dimensions.width), height: Int(dimensions.height))
    }
}

struct RecordingDevice: Identifiable, Hashable, Sendable {
    let id: String
    let name: String

    @concurrent static func cameras() async -> [RecordingDevice] {
        devices(types: [.builtInWideAngleCamera, .external, .continuityCamera], mediaType: .video)
    }

    @concurrent static func microphones() async -> [RecordingDevice] {
        devices(types: [.microphone], mediaType: .audio)
    }

    /// The camera's distinct capture sizes, largest first.
    @concurrent static func cameraResolutions(deviceID: String) async -> [CameraResolution] {
        guard let device = AVCaptureDevice(uniqueID: deviceID) else { return [] }
        return Set(device.formats.map(CameraResolution.init(format:)))
            .sorted { ($0.width * $0.height, $0.width) > ($1.width * $1.height, $1.width) }
    }

    /// The smallest free space among the volumes holding `urls`.
    @concurrent static func freeSpace(onVolumesOf urls: [URL]) async -> Int64? {
        urls.compactMap {
            try? $0.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                .volumeAvailableCapacityForImportantUsage
        }.min()
    }

    private static func devices(types: [AVCaptureDevice.DeviceType], mediaType: AVMediaType) -> [RecordingDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: mediaType, position: .unspecified)
            .devices
            .map { RecordingDevice(id: $0.uniqueID, name: $0.localizedName) }
    }
}
