import Foundation

extension ToolExecutor {
    func addTexts(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        apply(try TextTools.addTexts(editor.agentProjectState, args, measure: TextLayout.measure), to: editor)
    }

    func updateText(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        apply(try TextTools.updateText(editor.agentProjectState, args, measure: TextLayout.measure), to: editor)
    }
}
