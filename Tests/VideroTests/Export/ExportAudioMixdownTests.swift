import AVFoundation
import Testing
@testable import Videro

@Suite("Export audio mixdown")
struct ExportAudioMixdownTests {
    @Test func replacesEveryAudioTrackWithOneMixOfTheTimelineLength() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tone = dir.appendingPathComponent("tone.wav")
        try Self.writeTone(to: tone, seconds: 3)
        let timeline = Fixtures.timeline(fps: 30, tracks: [
            Fixtures.audioTrack(clips: [Fixtures.clip(mediaRef: "tone", mediaType: .audio, start: 0, duration: 60)]),
            Fixtures.audioTrack(clips: [Fixtures.clip(mediaRef: "tone", mediaType: .audio, start: 30, duration: 60)]),
        ])
        let result = try await CompositionBuilder.build(
            timeline: timeline, resolveURL: { _ in tone }, renderSize: CGSize(width: 640, height: 360)
        )
        #expect(result.composition.tracks(withMediaType: .audio).count == 2)

        let mixURL = try #require(try await ExportAudioMixdown.replaceAudio(in: result.composition, audioMix: result.audioMix))
        defer { try? FileManager.default.removeItem(at: mixURL) }

        let audioTracks = result.composition.tracks(withMediaType: .audio)
        #expect(audioTracks.count == 1)
        #expect(audioTracks.first?.timeRange == CMTimeRange(start: .zero, duration: CMTime(value: 90, timescale: 30)))
        let format = try #require(try await AVURLAsset(url: mixURL).loadTracks(withMediaType: .audio).first?.load(.formatDescriptions).first)
        #expect(format.audioStreamBasicDescription?.mFormatID == kAudioFormatLinearPCM)
    }

    @Test func compositionWithoutAudioIsLeftAlone() async throws {
        let composition = AVMutableComposition()
        #expect(try await ExportAudioMixdown.replaceAudio(in: composition, audioMix: nil) == nil)
    }

    private static func writeTone(to url: URL, seconds: Double) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let frames = AVAudioFrameCount(48_000 * seconds)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        for channel in 0..<Int(format.channelCount) {
            let samples = try #require(buffer.floatChannelData?[channel])
            for i in 0..<Int(frames) { samples[i] = 0.2 * sin(2 * .pi * 440 * Float(i) / 48_000) }
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }
}
