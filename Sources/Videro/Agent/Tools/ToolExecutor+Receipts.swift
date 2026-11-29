import Foundation

extension EditorViewModel {
    var agentProjectState: AgentProjectState {
        AgentProjectState(
            timeline: timeline,
            timelines: timelines,
            currentFrame: currentFrame,
            multicamGroups: multicamGroups,
            media: mediaAssets.map { AgentMedia(id: $0.id, type: $0.type, hasAudio: $0.hasAudio) },
            manifest: mediaManifest,
            ripplesMarkers: rippleTimelineMarkers
        )
    }
}

extension ToolExecutor {
    /// Commits a shared tool's edit through the editor's undo, as one action.
    func apply(_ edit: AgentEdit, to editor: EditorViewModel) -> ToolResult {
        let snapshot = MutationReceipt.snapshot(editor.timeline)
        if edit.timeline.markers != editor.timeline.markers { editor.timelineMarkerPreview = nil }
        editor.undo.perform(edit.actionName) {
            editor.withTimelineSwap(actionName: edit.actionName) { editor.timeline = edit.timeline }
        }
        editor.pruneStaleSelection()
        return .ok(MutationReceipt.json(editor.timeline, since: snapshot, touched: edit.touched, extra: edit.extra, notes: edit.notes))
    }

    func timelineSnapshot(_ editor: EditorViewModel) -> MutationReceipt.TimelineSnapshot {
        MutationReceipt.snapshot(editor.timeline)
    }

    func mutationResult(
        _ editor: EditorViewModel,
        since snapshot: MutationReceipt.TimelineSnapshot,
        touched: [String] = [],
        extra: [String: Any] = [:],
        notes: [String] = []
    ) -> ToolResult {
        .ok(MutationReceipt.json(editor.timeline, since: snapshot, touched: touched, extra: extra, notes: notes))
    }
}
