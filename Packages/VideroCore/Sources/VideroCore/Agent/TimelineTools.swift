import Foundation

/// create_timeline and set_active_timeline: add a timeline or bring one to the front.
public enum TimelineTools {
    /// A timeline to add to the project and make active, as one undoable action.
    public struct Creation {
        public let timeline: Timeline
        public let actionName: String
        /// The timeline it duplicates, whose view state the copy takes.
        public let sourceTimelineId: String?
        public let reply: String
    }

    public static func createTimeline(_ project: AgentProjectState, _ args: [String: Any]) throws -> Creation {
        try validateUnknownKeys(args, allowed: ["name", "from"], path: "create_timeline")
        let timeline: Timeline
        let note: String
        let actionName: String
        if let fromRef = args.string("from") {
            guard let source = project.timeline(for: fromRef), var copy = project.timelines.duplicate(of: fromRef) else {
                throw ToolError("No timeline with id '\(fromRef)'. get_media lists the project's timelines.")
            }
            let name = args.string("name")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !name.isEmpty { copy.name = name }
            timeline = copy
            actionName = "Duplicate Timeline (Agent)"
            note = "Duplicated \"\(source.name)\" and switched to the copy. Its clip and track ids are new — re-read get_timeline before editing."
        } else {
            timeline = project.timelines.newTimeline(name: args.string("name"), matching: project.timeline)
            actionName = "Create Timeline (Agent)"
            note = "Empty and now active; all edit tools target it."
        }
        let payload: [String: Any] = ["timelineId": timeline.id, "name": timeline.name, "active": true, "note": note]
        return Creation(timeline: timeline, actionName: actionName, sourceTimelineId: args.string("from"), reply: agentJSONString(payload) ?? "{}")
    }

    /// The timeline to bring to the front (unchanged when it already is) and the reply.
    public static func setActiveTimeline(_ project: AgentProjectState, _ args: [String: Any]) throws -> (timelineId: String, reply: String) {
        try validateUnknownKeys(args, allowed: ["timelineId"], path: "set_active_timeline")
        guard let id = args.string("timelineId") else { throw ToolError("timelineId is required") }
        guard let target = project.timeline(for: id) else {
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
        payload["note"] = project.timeline.id == target.id
            ? "Already the active timeline."
            : "Re-read get_timeline — clip and track ids from the previous timeline no longer apply."
        return (target.id, agentJSONString(payload) ?? "{}")
    }
}
