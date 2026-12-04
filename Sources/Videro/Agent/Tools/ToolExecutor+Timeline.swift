import Foundation

// create_timeline, set_active_timeline, manage_timelines; get_timeline itself lives in TimelineReading.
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

// MARK: - manage_timelines

extension ToolExecutor {
    func manageTimelines(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        try validateUnknownKeys(args, allowed: ["action", "timelineId", "name", "timelineIds"], path: "manage_timelines")
        let action = args.string("action") ?? "list"
        let allowed: Set<String> = switch action {
        case "list": ["action"]
        case "rename": ["action", "timelineId", "name"]
        case "delete": ["action", "timelineIds"]
        default: throw ToolError("manage_timelines: unknown action '\(action)'. Use list, rename, or delete.")
        }
        try validateUnknownKeys(args, allowed: allowed, path: "manage_timelines \(action)")

        switch action {
        case "rename": return try renameTimeline(editor, args)
        case "delete": return try deleteTimelines(editor, args)
        default: return .ok(agentJSONString(["timelines": timelineEntries(editor, detailed: true)]) ?? "{}")
        }
    }

    private func renameTimeline(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        let id = try args.requireString("timelineId")
        let timeline = try existingTimeline(id, editor: editor)
        let name = try args.requireString("name").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ToolError("manage_timelines rename: name must not be empty.") }
        guard timeline.name != name else {
            return .ok(agentJSONString(["timelineId": id, "name": name, "noChange": true]) ?? "{}")
        }
        editor.undo.perform("Rename Timeline") { editor.renameTimeline(id, to: name) }
        return .ok(agentJSONString(["timelineId": id, "name": name, "previousName": timeline.name]) ?? "{}")
    }

    private func deleteTimelines(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        var ids: [String] = []
        for id in args.stringArray("timelineIds") where !ids.contains(id) { ids.append(id) }
        guard !ids.isEmpty else { throw ToolError("manage_timelines delete: timelineIds is required.") }
        let deleted = try ids.map { id in
            let timeline = try existingTimeline(id, editor: editor)
            return ["timelineId": id, "name": timeline.name]
        }
        guard ids.count < editor.timelines.count else {
            throw ToolError("Can't delete every timeline — the project needs at least one.")
        }

        let activeBefore = editor.activeTimelineId
        editor.undo.perform(ids.count == 1 ? "Delete Timeline" : "Delete Timelines") {
            for id in ids { editor.deleteTimeline(id) }
        }

        var payload: [String: Any] = ["deleted": deleted]
        let nestRefs = nestClipCount(referencing: Set(ids), editor: editor)
        if nestRefs > 0 {
            payload["warnings"] = ["\(nestRefs) nest clip(s) still reference deleted timeline(s) and will render black."]
        }
        if editor.activeTimelineId != activeBefore {
            payload["activeTimelineId"] = editor.activeTimelineId
            payload["notes"] = ["Active timeline changed — re-read get_timeline."]
        }
        return .ok(agentJSONString(payload) ?? "{}")
    }

    private func existingTimeline(_ id: String, editor: EditorViewModel) throws -> Timeline {
        guard let timeline = editor.timeline(for: id) else {
            let known = editor.timelines.map { "\($0.id) (\($0.name))" }.joined(separator: ", ")
            throw ToolError("manage_timelines: no timeline with id '\(id)'. Timelines: \(known)")
        }
        return timeline
    }

    func nestClipCount(referencing timelineIds: Set<String>, editor: EditorViewModel) -> Int {
        editor.timelines.flatMap(\.tracks).flatMap(\.clips).filter { timelineIds.contains($0.mediaRef) }.count
    }
}

// MARK: - set_playhead

extension ToolExecutor {
    func setPlayhead(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        try validateUnknownKeys(args, allowed: ["frame"], path: "set_playhead")
        guard let frame = args.int("frame") else { throw ToolError("set_playhead: frame is required.") }
        let total = editor.timeline.totalFrames
        guard (0...total).contains(frame) else {
            throw ToolError("set_playhead: frame \(frame) is outside the timeline (0...\(total)).")
        }
        editor.seekToFrame(frame)
        return .ok(agentJSONString(["currentFrame": editor.currentFrame]) ?? "{}")
    }
}
