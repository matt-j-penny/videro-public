import Foundation

extension ToolExecutor {

    func setProjectSettings(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        let edit = try ProjectSettingsTools.setProjectSettings(editor.agentProjectState, args)
        editor.undo.perform(edit.actionName) {
            editor.applyTimelineSettings(edit.settings)
        }
        return .ok(edit.reply)
    }

    /// Matches the canvas to the first placed video; returns a note for the agent when anything changed or differs.
    func applySettingsIfNeededForAgent(_ editor: EditorViewModel, assets: [MediaAsset]) -> String? {
        let sync = PlacementTools.canvasSync(for: assets.map(MediaInfo.init(asset:)), in: editor.agentProjectState)
        if let settings = sync.settings { editor.applyTimelineSettings(settings) }
        return sync.note
    }
}
