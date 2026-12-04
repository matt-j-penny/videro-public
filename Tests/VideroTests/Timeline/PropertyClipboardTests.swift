import Foundation
import Testing
@testable import Videro

@Suite("Property clipboard")
@MainActor
struct PropertyClipboardTests {
    @Test func pastedPositionMatchesTheCopiedClipAndLeavesTheRestAlone() throws {
        var source = Fixtures.clip(id: "source", mediaType: .video, start: 0, duration: 60)
        source.transform.centerX = 0.2
        source.transform.centerY = 0.7
        source.transform.rotation = 12
        let target = Fixtures.clip(id: "target", mediaType: .video, start: 0, duration: 60)
        let editor = EditorViewModel()
        editor.timeline = Fixtures.timeline(tracks: [
            Fixtures.videoTrack(clips: [source]),
            Fixtures.videoTrack(clips: [target]),
        ])

        editor.copyProperty(.position, from: source)
        editor.pasteProperty(.position, to: [target.id])
        let updated = try #require(editor.clipFor(id: target.id))

        #expect(updated.topLeftAt(frame: 0).x == source.topLeftAt(frame: 0).x)
        #expect(updated.topLeftAt(frame: 0).y == source.topLeftAt(frame: 0).y)
        #expect(updated.transform.rotation == target.transform.rotation)
    }

    @Test func scaleFromFootageSkipsTextBecauseTextScaleIsAFontSize() {
        let source = Fixtures.clip(id: "source", mediaType: .video, start: 0, duration: 60)
        let video = Fixtures.clip(id: "video", mediaType: .video, start: 60, duration: 60)
        let text = Fixtures.clip(id: "text", mediaRef: "", mediaType: .text, start: 0, duration: 60)
        let editor = EditorViewModel()
        editor.timeline = Fixtures.timeline(tracks: [Fixtures.videoTrack(clips: [source, video]), Fixtures.videoTrack(clips: [text])])

        editor.copyProperty(.scale, from: source)

        #expect(editor.propertyPasteTargets(.scale, in: [video.id, text.id]) == [video.id])
        #expect(editor.propertyPasteTargets(.rotation, in: [video.id]).isEmpty)
    }
}
