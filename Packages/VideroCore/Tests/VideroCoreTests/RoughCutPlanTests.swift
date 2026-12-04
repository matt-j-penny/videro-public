import Foundation
import Testing
@testable import VideroCore

@Suite("RoughCutPlan")
struct RoughCutPlanTests {
    private func words(_ text: String, clipId: String = "a", trackIndex: Int = 0) -> [TimelineWord] {
        text.split(separator: " ").enumerated().map { i, word in
            TimelineWord(
                index: i, clipId: clipId, trackIndex: trackIndex, clipStartFrame: 0, clipEndFrame: 1000,
                text: String(word), startFrame: i * 10, endFrame: i * 10 + 8
            )
        }
    }

    @Test(arguments: [
        ("so um this is it", [1]),
        ("Um, this is it.", [0]),
        ("helps me take helps me take notes", [0, 1, 2]),
        ("but this, But this works", [0, 1]),
        ("that that works", []),
        ("this works fine", []),
    ])
    func cutsFillersAndTheFirstCopyOfARepeatedPhrase(text: String, expected: [Int]) {
        #expect(RoughCutPlan.badTakeWordIndices(words(text), fillerWords: ["um", "uh"]) == expected)
    }

    @Test func keepsARepeatThatCrossesAnEditPoint() {
        let split = words("we can", clipId: "a") + words("we can go", clipId: "b").map {
            TimelineWord(index: $0.index + 2, clipId: $0.clipId, trackIndex: 0, clipStartFrame: 0, clipEndFrame: 1000,
                         text: $0.text, startFrame: $0.startFrame, endFrame: $0.endFrame)
        }
        #expect(RoughCutPlan.badTakeWordIndices(split, fillerWords: []).isEmpty)
    }

    @Test func dialogueTracksKeepTheBusierMicWhenTwoSpeakAtOnce() {
        func word(_ index: Int, clip: String, track: Int, start: Int, end: Int) -> TimelineWord {
            TimelineWord(index: index, clipId: clip, trackIndex: track, clipStartFrame: start, clipEndFrame: end,
                         text: "w", startFrame: start, endFrame: start + 5)
        }
        let timeline = Timeline(name: "Main", fps: 30, tracks: [
            Track(type: .video, clips: []), Track(type: .audio, clips: []),
            Track(type: .audio, clips: []), Track(type: .audio, clips: []),
        ])
        let transcript = TimelineTranscript(words: [
            word(0, clip: "lav", track: 1, start: 0, end: 100),
            word(1, clip: "boom", track: 2, start: 0, end: 100), word(2, clip: "boom", track: 2, start: 0, end: 100),
            word(3, clip: "take2", track: 3, start: 100, end: 200),
            word(4, clip: "camera", track: 0, start: 0, end: 100),
        ], skipped: [])

        #expect(RoughCutPlan.dialogueTrackIndices(transcript, in: timeline) == [2, 3])
    }

    @Test func sourceEnvelopeLoudnessMatchesAnEnvelopeOfTheClipsSpan() throws {
        let samples = (0..<4000).map { Float($0 % 97) }
        let source = AudioEnvelope(hopSeconds: 0.0025, samples: samples)
        let clip = Clip(id: "c", mediaRef: "m", mediaType: .audio, startFrame: 30, durationFrames: 60, trimStartFrame: 15)
        let span = AudioEnvelope(hopSeconds: 0.0025, samples: Array(samples[200...]))

        let fromSource = try #require(ClipLoudness.frames(of: clip, fps: 30, sourceEnvelope: source))
        let fromSpan = try #require(ClipLoudness.frames(of: clip, fps: 30, envelope: span))

        #expect(fromSource.start == fromSpan.start)
        #expect(fromSource.frames == fromSpan.frames)
    }
}
