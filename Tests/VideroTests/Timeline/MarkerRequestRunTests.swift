import Testing
@testable import Videro

struct MarkerRequestRunTests {
    private func marker(_ id: String, frame: Int = 0, comment: String = "Cut this", status: TimelineMarker.Status = .open) -> TimelineMarker {
        TimelineMarker(id: id, name: id, startFrame: frame, comment: comment, status: status)
    }

    @Test func requestsAreOpenCommentedMarkersInTimelineOrder() {
        let markers = [
            marker("late", frame: 90),
            marker("blank", comment: "  "),
            marker("done", status: .review),
            marker("early", frame: 10),
        ]
        #expect(MarkerRequestRun.requests(in: markers).map(\.id) == ["early", "late"])
    }

    @Test func progressCountsMarkersNoLongerOpen() {
        let run = MarkerRequestRun(markerIDs: ["a", "b", "c", "d"], streamGeneration: 1)
        let markers = [marker("a", status: .review), marker("b"), marker("c", status: .resolved), marker("other")]
        #expect(run.progress(in: markers) == 0.75)
    }

    @Test func promptNamesEveryMarkerIDAndComment() {
        let prompt = MarkerRequestRun.prompt(for: [marker("m1", frame: 24, comment: "Zoom in here")])
        #expect(prompt.contains("markerId m1"))
        #expect(prompt.contains("frame 24"))
        #expect(prompt.contains("Zoom in here"))
    }
}
