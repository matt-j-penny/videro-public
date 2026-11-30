import Foundation

extension ToolExecutor {
    func setMasks(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        apply(try ColorTools.setMasks(editor.agentProjectState, args), to: editor)
    }
}
