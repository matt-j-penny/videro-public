import AVFoundation

/// Writes one audio stream to an AAC file. Not thread-safe: confined to the recorder that owns it.
final class RecordingAudioWriter {
    static let sampleRate = 48_000
    static let channelCount = 2
    static let fragmentInterval = CMTime(value: 1, timescale: 1)
    /// What a capture output should deliver: the PCM that ScreenCaptureKit hands over, so every source encodes the same way.
    static var captureSettings: [String: Any] { [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: sampleRate,
        AVNumberOfChannelsKey: channelCount,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsNonInterleaved: false,
        AVLinearPCMIsBigEndianKey: false,
    ] }

    private let url: URL
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private var sessionStarted = false
    private var hasSamples = false
    private var writtenUntil = CMTime.invalid
    private var appendedCount = 0
    private var rejections: [Rejection: Int] = [:]
    private var firstRejection: String?

    private enum Rejection: String {
        case notStarted, notWriting, notReady, noData, overlap, appendFailed
    }

    init(url: URL) throws {
        self.url = url
        writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
        writer.movieFragmentInterval = Self.fragmentInterval
        input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: Self.sampleRate,
            AVNumberOfChannelsKey: Self.channelCount,
            AVEncoderBitRateKey: 192_000,
        ])
        input.expectsMediaDataInRealTime = true
        writer.add(input)
        guard writer.startWriting() else {
            throw writer.error ?? CocoaError(.fileWriteUnknown)
        }
    }

    /// Samples before `time` are trimmed, so the file starts at the screen movie's first frame.
    func start(at time: CMTime) {
        guard !sessionStarted, writer.status == .writing else { return }
        writer.startSession(atSourceTime: time)
        writtenUntil = time
        sessionStarted = true
    }

    /// Returns whether the samples were written. AAC files keep no gaps, so any gap before these samples is filled with
    /// silence to hold sync, and samples that overlap what is already written are dropped.
    @discardableResult
    func append(_ sampleBuffer: CMSampleBuffer) -> Bool {
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard sessionStarted else { return reject(.notStarted, at: time) }
        guard writer.status == .writing else {
            if rejections[.notWriting] == nil {
                Log.recording.error("audio writer stopped writing after \(appendedCount) buffers, input \(Self.formatSummary(of: sampleBuffer)): \(Log.detail(writer.error ?? CocoaError(.fileWriteUnknown)))")
            }
            return reject(.notWriting, at: time)
        }
        guard input.isReadyForMoreMediaData else { return reject(.notReady, at: time) }
        guard CMSampleBufferDataIsReady(sampleBuffer), CMSampleBufferGetNumSamples(sampleBuffer) > 0 else {
            return reject(.noData, at: time)
        }
        guard time >= writtenUntil - Self.timingTolerance else { return reject(.overlap, at: time) }
        if time > writtenUntil + Self.timingTolerance,
           let silence = Self.silence(matching: sampleBuffer, from: writtenUntil, to: time) {
            input.append(silence)
        }
        guard input.append(sampleBuffer) else {
            if writer.status == .failed {
                Log.recording.error("audio writer failed at \(time.seconds)s after writing until \(writtenUntil.seconds)s: \(Log.detail(writer.error ?? CocoaError(.fileWriteUnknown)))")
            }
            return reject(.appendFailed, at: time)
        }
        hasSamples = true
        appendedCount += 1
        writtenUntil = time + CMSampleBufferGetDuration(sampleBuffer)
        return true
    }

    private static func formatSummary(of sampleBuffer: CMSampleBuffer) -> String {
        guard let description = CMSampleBufferGetFormatDescription(sampleBuffer),
              let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee else { return "unknown" }
        return "\(format.mSampleRate)Hz \(format.mChannelsPerFrame)ch \(format.mBitsPerChannel)bit flags=\(format.mFormatFlags)"
    }

    private func reject(_ rejection: Rejection, at time: CMTime) -> Bool {
        rejections[rejection, default: 0] += 1
        if firstRejection == nil {
            firstRejection = "\(rejection.rawValue) at \(time.seconds)s, written until \(writtenUntil.seconds)s"
        }
        return false
    }

    /// Returns whether the file holds audio. An empty file is removed; one whose writer failed is kept for recovery.
    func finish(at time: CMTime, isolation: isolated (any Actor)? = #isolation) async -> Bool {
        if !rejections.isEmpty {
            let counts = rejections.map { "\($0.key.rawValue)=\($0.value)" }.sorted().joined(separator: " ")
            Log.recording.warning(
                "audio writer appended=\(appendedCount) rejected \(counts); first \(firstRejection ?? "none"); end \(time.seconds)s"
            )
        }
        guard sessionStarted, hasSamples else {
            cancel()
            return false
        }
        if writer.status == .writing {
            writer.endSession(atSourceTime: time)
            input.markAsFinished()
            await writer.finishWriting()
        }
        if writer.status == .completed { return true }
        Log.recording.error("audio writer could not finish: \(Log.detail(writer.error ?? CocoaError(.fileWriteUnknown)))")
        return await RecordingTakeStore.isReadableMedia(at: url)
    }

    func cancel() {
        if writer.status == .writing { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: url)
    }

    static let maximumLeadingSilenceSeconds = 600.0
    // ponytail: capture timestamps jitter by about a millisecond; gaps and overlaps under this are left alone.
    static let timingTolerance = CMTime(value: 10, timescale: 1000)

    static func silence(matching sampleBuffer: CMSampleBuffer, from start: CMTime, to end: CMTime) -> CMSampleBuffer? {
        guard let description = CMSampleBufferGetFormatDescription(sampleBuffer) else { return nil }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        let seconds = (end - start).seconds
        guard seconds.isFinite, seconds > 0, seconds <= maximumLeadingSilenceSeconds, format.sampleRate > 0 else { return nil }
        let frames = AVAudioFrameCount((seconds * format.sampleRate).rounded())
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        for audioBuffer in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList) {
            memset(audioBuffer.mData, 0, Int(audioBuffer.mDataByteSize))
        }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(format.sampleRate)),
            presentationTimeStamp: start,
            decodeTimeStamp: .invalid
        )
        var silence: CMSampleBuffer?
        guard CMSampleBufferCreate(
            allocator: kCFAllocatorDefault,
            dataBuffer: nil,
            dataReady: false,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: description,
            sampleCount: CMItemCount(frames),
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &silence
        ) == noErr, let silence,
            CMSampleBufferSetDataBufferFromAudioBufferList(
                silence,
                blockBufferAllocator: kCFAllocatorDefault,
                blockBufferMemoryAllocator: kCFAllocatorDefault,
                flags: 0,
                bufferList: buffer.audioBufferList
            ) == noErr else { return nil }
        return silence
    }
}
