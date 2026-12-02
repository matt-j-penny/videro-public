import Foundation

extension ToolExecutor {
    /// Sets or clears a speed ramp on clips; linked partners follow so audio and video stay in sync.
    func setSpeedRamp(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        apply(try SpeedRampTools.setSpeedRamp(editor.agentProjectState, args), to: editor)
    }
}
