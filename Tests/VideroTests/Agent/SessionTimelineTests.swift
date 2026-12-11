import Foundation
import Testing
@testable import Videro

@Suite("agent session timeline")
@MainActor
struct SessionTimelineTests {
    private func harnessWithSecondTimeline() -> (ToolHarness, first: String, second: String) {
        let harness = ToolHarness()
        harness.editor.timeline.name = "Cut"
        var review = Timeline()
        review.name = "Review"
        harness.editor.addTimeline(review, viewStateFrom: nil, actionName: "Add Timeline", activate: false)
        return (harness, harness.editor.activeTimelineId, review.id)
    }

    @Test func timelineSwitchInTheEditorDoesNotRedirectEdits() async {
        let (harness, first, second) = harnessWithSecondTimeline()
        #expect(!(await harness.runRaw("get_timeline")).isError)

        harness.editor.activateTimeline(second)
        let timelinesBefore = harness.editor.timelines
        let read = await harness.runRaw("get_timeline")
        let edit = await harness.runRaw("create_timeline", args: ["name": "Stray"])

        #expect(read.isError)
        #expect(ToolHarness.textOf(read).contains("'Cut'"))
        #expect(ToolHarness.textOf(read).contains("'Review'"))
        #expect(edit.isError)
        #expect(harness.editor.timelines == timelinesBefore)
        #expect(harness.executor.sessionTimelineId == first)
    }

    @Test func setActiveTimelineChoosesTheTimelineToEdit() async {
        let (harness, first, second) = harnessWithSecondTimeline()
        _ = await harness.runRaw("get_timeline")
        harness.editor.activateTimeline(second)

        #expect(!(await harness.runRaw("set_active_timeline", args: ["timelineId": second])).isError)
        #expect(!(await harness.runRaw("get_timeline")).isError)

        harness.editor.activateTimeline(first)
        #expect((await harness.runRaw("get_timeline")).isError)
        #expect(!(await harness.runRaw("set_active_timeline", args: ["timelineId": second])).isError)
        #expect(harness.editor.activeTimelineId == second)
        #expect(!(await harness.runRaw("get_timeline")).isError)
    }

    @Test func projectLevelToolsStillRunOnAnotherTimeline() async {
        let (harness, first, second) = harnessWithSecondTimeline()
        _ = await harness.runRaw("get_timeline")
        harness.editor.activateTimeline(second)

        #expect(!(await harness.runRaw("get_media")).isError)
        #expect(!(await harness.runRaw("manage_timelines")).isError)
        #expect(harness.executor.sessionTimelineId == first)
    }

    @Test func deletedSessionTimelineIsReported() async {
        let (harness, first, second) = harnessWithSecondTimeline()
        _ = await harness.runRaw("get_timeline")
        harness.editor.activateTimeline(second)
        harness.editor.deleteTimeline(first)

        let result = await harness.runRaw("get_timeline")

        #expect(result.isError)
        #expect(ToolHarness.textOf(result).contains("was deleted"))
    }

    @Test func chatTurnStartsOnTheTimelineInFront() async {
        let (harness, _, second) = harnessWithSecondTimeline()
        _ = await harness.runRaw("get_timeline")
        harness.editor.activateTimeline(second)

        harness.executor.followVisibleTimeline()

        #expect(!(await harness.runRaw("get_timeline")).isError)
        #expect(harness.executor.sessionTimelineId == second)
    }
}
