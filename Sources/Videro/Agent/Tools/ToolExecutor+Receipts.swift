import Foundation

extension EditorViewModel {
    var agentProjectState: AgentProjectState {
        AgentProjectState(
            timeline: timeline,
            timelines: timelines,
            currentFrame: currentFrame,
            multicamGroups: multicamGroups,
            media: mediaAssets.map(MediaInfo.init(asset:)),
            manifest: mediaManifest,
            ripplesMarkers: rippleTimelineMarkers,
            selectedClipIds: selectedClipIds,
            selectedRange: selectedTimelineRange.map(\.normalized).flatMap { $0.isValid ? $0.startFrame..<$0.endFrame : nil },
            mediaPaths: Dictionary(mediaAssets.filter(\.url.isFileURL).map { ($0.id, $0.url.path) }) { first, _ in first },
            offlineMediaIds: missingMediaRefs
        )
    }

    /// Commits a shared edit through the editor's undo, as one action.
    func commit(_ edit: AgentEdit) {
        if edit.timeline.markers != timeline.markers { timelineMarkerPreview = nil }
        undo.perform(edit.actionName) {
            if let settings = edit.settings { applyTimelineSettings(settings) }
            withTimelineSwap(actionName: edit.actionName) { timeline = edit.timeline }
        }
        pruneStaleSelection()
    }
}

extension ToolExecutor {
    /// Commits a shared tool's edit through the editor's undo, as one action.
    func apply(_ edit: AgentEdit, to editor: EditorViewModel) -> ToolResult {
        let snapshot = MutationReceipt.snapshot(editor.timeline)
        editor.commit(edit)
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
