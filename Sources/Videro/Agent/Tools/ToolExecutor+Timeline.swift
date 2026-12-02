import Foundation

// create_timeline, set_active_timeline; get_timeline itself lives in TimelineReading.
extension ToolExecutor {
    func getTimeline(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        .ok(try TimelineReading.getTimeline(editor.agentProjectState, args))
    }

    func timelineEntries(_ editor: EditorViewModel, detailed: Bool = false) -> [[String: Any]] {
        detailed
            ? TimelineReading.detailedTimelineEntries(editor.timelines, activeTimelineId: editor.activeTimelineId, folders: editor.folders)
            : TimelineReading.timelineEntries(editor.timelines, activeTimelineId: editor.activeTimelineId)
    }

    func createTimeline(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        let creation = try TimelineTools.createTimeline(editor.agentProjectState, args)
        editor.undo.perform(creation.actionName) {
            editor.addTimeline(creation.timeline, viewStateFrom: creation.sourceTimelineId, actionName: creation.actionName)
        }
        editor.revealTimelineTabBarIfMultiple()
        return .ok(creation.reply)
    }

    func setActiveTimeline(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        let target = try TimelineTools.setActiveTimeline(editor.agentProjectState, args)
        editor.activateTimeline(target.timelineId)
        editor.revealTimelineTabBarIfMultiple()
        return .ok(target.reply)
    }
}
