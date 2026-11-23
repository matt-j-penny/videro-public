import AVFoundation
import Testing
@testable import Vidiot

@Suite("Speed-changed audio export")
struct SpeedChangedAudioExportTests {
    private static let sampleRate = 48_000.0
    private static let clickInterval = 0.5
    private static let sourceSeconds = 40.0

    // Above 2x the time-stretch thins 10 ms clicks below the detector's threshold, so those speeds can't be measured this way.
    @Test(arguments: [0.75, 1.3])
    func clicksStayOnTheirTimelinePositions(speed: Double) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("clicks.wav")
        try Self.writeClicks(to: source)

        let fps = 30
        let durationFrames = Int(Self.sourceSeconds / speed * Double(fps)) - fps
        let clip = Fixtures.clip(mediaRef: "clicks", mediaType: .audio, start: 0, duration: durationFrames, speed: speed)
        let timeline = Fixtures.timeline(fps: fps, tracks: [Fixtures.audioTrack(clips: [clip])])
        let result = try await CompositionBuilder.build(
            timeline: timeline,
            resolveURL: { _ in source },
            renderSize: CGSize(width: 1920, height: 1080)
        )

        let output = dir.appendingPathComponent("out.m4a")
        let session = try #require(AVAssetExportSession(asset: result.composition, presetName: AVAssetExportPresetAppleM4A))
        session.audioMix = result.audioMix
        session.audioTimePitchAlgorithm = CompositionBuilder.audioTimePitchAlgorithm
        try await session.export(to: output, as: .m4a)

        let clicks = try await Self.clickTimes(in: output)
        let timelineSeconds = Double(durationFrames) / Double(fps)
        let expected = stride(from: 0.0, to: Self.sourceSeconds, by: Self.clickInterval)
            .map { $0 / speed }
            .filter { $0 > 0.2 && $0 < timelineSeconds - 0.2 }
        #expect(clicks.count >= expected.count - 1, "found \(clicks.count) of \(expected.count) clicks at speed \(speed)")
        let worst = expected.map { want in clicks.map { abs($0 - want) }.min() ?? .infinity }.max() ?? .infinity
        #expect(worst < 0.03, "worst click offset \(worst)s at speed \(speed)")
    }

    private static func writeClicks(to url: URL) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2))
        let frames = AVAudioFrameCount(sourceSeconds * sampleRate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let burst = Int(0.01 * sampleRate)
        for click in stride(from: 0.0, to: sourceSeconds, by: clickInterval) {
            let start = Int(click * sampleRate)
            for i in 0..<burst where start + i < Int(frames) {
                let sample = Float(sin(2 * Double.pi * 1000 * Double(i) / sampleRate)) * 0.9
                buffer.floatChannelData?[0][start + i] = sample
                buffer.floatChannelData?[1][start + i] = sample
            }
        }
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16,
        ])
        try file.write(from: buffer)
    }

    private static func clickTimes(in url: URL) async throws -> [Double] {
        let file = try AVAudioFile(forReading: url)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let rate = file.processingFormat.sampleRate
        let samples = UnsafeBufferPointer(start: buffer.floatChannelData?[0], count: Int(buffer.frameLength))
        var times: [Double] = []
        var index = 0
        let refractory = Int(0.1 * rate)
        while index < samples.count {
            if abs(samples[index]) > 0.2 {
                times.append(Double(index) / rate)
                index += refractory
            } else {
                index += 1
            }
        }
        return times
    }
}
