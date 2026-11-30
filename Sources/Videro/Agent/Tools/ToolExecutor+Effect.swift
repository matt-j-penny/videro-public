import Foundation

extension ToolExecutor {
    func applyEffect(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        apply(try ColorTools.applyEffect(editor.agentProjectState, args), to: editor)
    }
}
