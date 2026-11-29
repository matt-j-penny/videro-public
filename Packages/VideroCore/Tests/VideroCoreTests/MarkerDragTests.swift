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
