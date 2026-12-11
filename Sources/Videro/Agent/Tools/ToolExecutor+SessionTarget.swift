import Foundation

extension ToolName {
    private static let timelineIndependent: Set<ToolName> = [
        .getMedia, .importMedia, .organizeMedia, .manageExports,
        .setActiveTimeline, .manageTimelines,
    ]

    var targetsSessionTimeline: Bool {
        !Self.timelineIndependent.contains(self)
    }

    func retargetsSessionTimeline(followedActiveTimeline: Bool) -> Bool {
        switch self {
        case .setActiveTimeline: true
        case .createTimeline, .manageTimelines, .organizeMedia, .undo, .redo: followedActiveTimeline
        default: false
        }
    }
}

extension ToolExecutor {
    /// A new MCP session adopts a project only when there is no other it could mean.
    func bindOnlyOpenProjectIfUnresolved() {
        guard isExternalSession, !hasResolvedProject else { return }
        let open = AppState.shared.openProjects
        guard open.count == 1 else { return }
        bindProject(open[0])
    }

    /// The in-app chat starts each user turn on the timeline in front.
    func followVisibleTimeline() {
        sessionTimelineId = editor?.activeTimelineId
    }

    var unavailableEditorMessage: String {
        guard isExternalSession else { return "Editor not available" }
        if hasResolvedProject {
            return "The project this session was editing is closed, so nothing was changed. "
                + "Call manage_project action='list', then action='open' with the project to edit."
        }
        let open = AppState.shared.openProjects
        guard !open.isEmpty else {
            return "No project is open. Call manage_project action='list', then action='open' or action='create'."
        }
        let visible = frontmostProject
        let listed = open.map { project in
            let name = project.displayName ?? Project.defaultProjectName
            let path = project.fileURL?.path ?? ""
            return "'\(name)' (\(path))" + (project === visible ? " [visible]" : "")
        }.joined(separator: ", ")
        return "\(open.count) projects are open, so this session is not bound to one yet and nothing was changed: "
            + "\(listed). Call manage_project action='open' with the path of the project to edit."
    }

    func requireSessionTimeline(for tool: ToolName, editor: EditorViewModel) throws {
        guard tool.targetsSessionTimeline,
              let sessionTimelineId,
              sessionTimelineId != editor.activeTimelineId else { return }
        let shown = editor.timeline
        guard let own = editor.timeline(for: sessionTimelineId) else {
            throw ToolError(
                "The timeline this session was editing was deleted, so nothing was changed. "
                    + "The editor shows '\(shown.name)' (\(shown.id)). "
                    + "Call set_active_timeline with the timeline to edit, then re-read get_timeline."
            )
        }
        throw ToolError(
            "This session is editing timeline '\(own.name)' (\(own.id)), but the editor now shows "
                + "'\(shown.name)' (\(shown.id)), so nothing was changed. "
                + "To keep editing '\(own.name)', call set_active_timeline with its id, which brings it back to the front. "
                + "To edit '\(shown.name)' instead, call set_active_timeline with its id. Re-read get_timeline after either."
        )
    }
}
