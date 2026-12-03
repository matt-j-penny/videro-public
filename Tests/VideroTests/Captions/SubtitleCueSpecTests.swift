import Foundation
import Testing
@testable import Videro

@Suite struct SubtitleCueSpecTests {
    private func build(_ cues: [SubtitleCue]) async throws -> [TextClipSpec] {
        try CaptionSpecBuilder.build(
            cues: cues, fps: 30, canvasWidth: 1920, canvasHeight: 1080,
            style: .caption, center: (0.5, 0.9), measure: TextLayout.measure
        )
    }

    @Test func convertsCueSecondsToFramesInOneGroupClampingSubFrameCues() async throws {
        let specs = try await build([
            SubtitleCue(text: "one", startSeconds: 1.0, endSeconds: 2.5),
            SubtitleCue(text: "blip", startSeconds: 3.0, endSeconds: 3.01),
        ])
        #expect(specs.map(\.startFrame) == [30, 90])
        #expect(specs.map(\.durationFrames) == [45, 1])
        #expect(specs.allSatisfy { $0.transform != nil })
        let groupId = try #require(specs.first?.captionGroupId)
        #expect(specs.allSatisfy { $0.captionGroupId == groupId })
    }

    @Test func resolvesOverlapsWithoutClosingGaps() async throws {
        let specs = try await build([
            SubtitleCue(text: "overlapping", startSeconds: 0, endSeconds: 1.0),
            SubtitleCue(text: "next", startSeconds: 0.9, endSeconds: 2.0),
            SubtitleCue(text: "after gap", startSeconds: 2.2, endSeconds: 3.0),
        ])
        #expect(specs.map(\.startFrame) == [0, 27, 66])
        #expect(specs.map(\.durationFrames) == [27, 33, 24])
    }
}
