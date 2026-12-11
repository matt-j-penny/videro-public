import AVFoundation
import Testing
@testable import Videro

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
        // A multiple of 20 frames keeps the source span a whole number of frames at both speeds,
        // so CompositionBuilder's whole-frame source span doesn't add its own rate error.
        let durationFrames = (Int(Self.sourceSeconds / speed * Double(fps)) - fps) / 20 * 20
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
        let measured = clicks.filter { $0 > 0.2 && $0 < timelineSeconds - 0.2 }
        let tolerance = 0.03
        let missing = expected.filter { want in !measured.contains { abs($0 - want) < tolerance } }
        #expect(missing.count <= 1, "missing clicks at \(missing) for speed \(speed)")
        let worst = measured.map { found in expected.map { abs($0 - found) }.min() ?? .infinity }.max() ?? .infinity
        #expect(worst < tolerance, "worst measured click offset \(worst)s at speed \(speed)")
    }

    /// A ramped clip: every source click lands where the speed curve says it should on the timeline.
    @Test func clicksFollowASpeedRamp() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("clicks.wav")
        try Self.writeClicks(to: source)

        let fps = 30
        let durationFrames = 900
        var clip = Fixtures.clip(mediaRef: "clicks", mediaType: .audio, start: 0, duration: durationFrames, speed: 1)
        // 0.7x at the start to 1.3x at the end: inside the range the click detector can follow.
        clip.speedCurve = try #require(SpeedCurve(points: [.init(position: 0, factor: 0.7), .init(position: 1, factor: 1.3)]))
        let timeline = Fixtures.timeline(fps: fps, tracks: [Fixtures.audioTrack(clips: [clip])])
        let result = try await CompositionBuilder.build(
            timeline: timeline, resolveURL: { _ in source }, renderSize: CGSize(width: 1920, height: 1080)
        )
        let output = dir.appendingPathComponent("out.m4a")
        let session = try #require(AVAssetExportSession(asset: result.composition, presetName: AVAssetExportPresetAppleM4A))
        session.audioMix = result.audioMix
        session.audioTimePitchAlgorithm = CompositionBuilder.audioTimePitchAlgorithm
        try await session.export(to: output, as: .m4a)

        let clicks = try await Self.clickTimes(in: output)
        let timelineSeconds = Double(durationFrames) / Double(fps)
        let expected = stride(from: 0.0, to: timelineSeconds, by: Self.clickInterval)
            .map { clip.timelineOffset(atSourceFramesPlayed: $0 * Double(fps)) / Double(fps) }
            .filter { $0 > 0.3 && $0 < timelineSeconds - 0.3 }
        let offsets = expected.map { want in clicks.map { abs($0 - want) }.min() ?? .infinity }.sorted()
        // The middle click of an unramped clip would sit 1.3 s away from where the ramp puts it.
        #expect(offsets[offsets.count / 2] < 0.04, "median click offset \(offsets[offsets.count / 2])s")
        #expect(offsets[offsets.count * 9 / 10] < 0.08, "90th percentile click offset \(offsets[offsets.count * 9 / 10])s")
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
