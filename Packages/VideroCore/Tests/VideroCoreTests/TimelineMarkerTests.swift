import Testing
import VideroCore

struct MarkerDragTests {
    private let range = TimelineMarker(id: "m", name: "M", startFrame: 40, durationFrames: 20)

    @Test(arguments: [(55, 55), (-12, 0)])
    func movingKeepsTheDurationAndStopsAtFrameZero(frame: Int, start: Int) {
        let moved = range.dragged(to: frame, movingEnd: false)
        #expect(moved.startFrame == start && moved.durationFrames == 20)
    }

    @Test(arguments: [(90, 50), (10, 0)])
    func movingTheEndKeepsTheStartAndStopsAtIt(frame: Int, duration: Int) {
        let resized = range.dragged(to: frame, movingEnd: true)
        #expect(resized.startFrame == 40 && resized.durationFrames == duration)
    }

    @Test func eitherEndOfAMovingRangeSnaps() {
        #expect(range.dragSnapProbes(movingEnd: false) == [0, 20])
        #expect(range.dragSnapProbes(movingEnd: true) == [0])
    }
}

struct VoiceNoteTests {
    @Test(arguments: [
        ("", "", ""),
        ("  Cut the   pause\nhere ", "", "Cut the pause here"),
        ("Tighten this", "Check audio", "Check audio\nTighten this"),
    ])
    func dictationGoesToCommentAndLeavesName(transcript: String, existing: String, comment: String) {
        var marker = TimelineMarker(name: "Marker 1", startFrame: 12, comment: existing)
        marker.applyVoiceNote(transcript, color: .init(r: 1, g: 0, b: 0))
        #expect(marker.name == "Marker 1")
        #expect(marker.color == .init(r: 1, g: 0, b: 0))
        #expect(marker.comment == comment)
    }

    @Test func dictationIsCutToCommentLimit() {
        var marker = TimelineMarker(name: "Marker 1", startFrame: 0)
        marker.applyVoiceNote(String(repeating: "x", count: TimelineMarker.maximumCommentLength + 10), color: TimelineMarker.defaultColor)
        #expect(marker.comment.count == TimelineMarker.maximumCommentLength)
    }
}
