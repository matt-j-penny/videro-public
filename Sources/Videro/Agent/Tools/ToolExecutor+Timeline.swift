import Foundation

// create_timeline, set_active_timeline; get_timeline itself lives in TimelineReading.
extension ToolExecutor {
    func getTimeline(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        .ok(try TimelineReading.getTimeline(editor.agentProjectState, args))
    }

    func timelineEntries(_ editor: EditorViewModel, detailed: Bool = false) -> [[String: Any]] {
        TimelineReading.timelineEntries(editor.timelines, activeTimelineId: editor.activeTimelineId, details: detailed ? { t in
            var e: [String: Any] = ["durationSeconds": Double(t.totalFrames) / Double(max(t.fps, 1))]
            if let path = self.folderPathString(t.folderId, editor: editor) { e["folder"] = path }
            return e
        } : nil)
    }

    func createTimeline(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        try validateUnknownKeys(args, allowed: ["name", "from"], path: "create_timeline")
        let id: String
        let note: String
        if let fromRef = args.string("from") {
            guard let source = editor.timeline(for: fromRef) else {
                throw ToolError("No timeline with id '\(fromRef)'. get_media lists the project's timelines.")
            }
            id = try editor.undo.perform("Duplicate Timeline (Agent)") {
                guard let newId = editor.duplicateTimeline(fromRef) else {
                    throw ToolError("Couldn't duplicate \"\(source.name)\".")
                }
                if let name = args.string("name") { editor.renameTimeline(newId, to: name) }
                return newId
            }
            note = "Duplicated \"\(source.name)\" and switched to the copy. Its clip and track ids are new — re-read get_timeline before editing."
        } else {
            id = editor.undo.perform("Create Timeline (Agent)") {
                editor.createTimeline(name: args.string("name"))
            }
            note = "Empty and now active; all edit tools target it."
        }
        editor.revealTimelineTabBarIfMultiple()
        let payload: [String: Any] = [
            "timelineId": id,
            "name": editor.timeline(for: id)?.name ?? "",
            "active": true,
            "note": note,
        ]
        return .ok(agentJSONString(payload) ?? "{}")
    }

    func setActiveTimeline(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        try validateUnknownKeys(args, allowed: ["timelineId"], path: "set_active_timeline")
        guard let id = args.string("timelineId") else { throw ToolError("timelineId is required") }
        guard let target = editor.timeline(for: id) else {
            throw ToolError("No timeline with id '\(id)'. get_media lists the project's timelines.")
        }
        var payload: [String: Any] = [
            "timelineId": target.id,
            "name": target.name,
            "active": true,
            "totalFrames": target.totalFrames,
            "fps": target.fps,
            "trackCount": target.tracks.count,
        ]
        if editor.activeTimelineId == target.id {
            payload["note"] = "Already the active timeline."
        } else {
            editor.activateTimeline(target.id)
            payload["note"] = "Re-read get_timeline — clip and track ids from the previous timeline no longer apply."
        }
        editor.revealTimelineTabBarIfMultiple()
        return .ok(agentJSONString(payload) ?? "{}")
    }

}
