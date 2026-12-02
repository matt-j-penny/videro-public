import Foundation

extension ToolExecutor {
    func applyLayout(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        place(try LayoutTools.applyLayout(editor.agentProjectState, args), on: editor)
    }
}
