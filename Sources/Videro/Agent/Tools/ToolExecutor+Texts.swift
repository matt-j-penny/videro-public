import Foundation

extension ToolExecutor {
    func addTexts(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        var args = args
        if let brand = EditingProfileStore.shared.activeProfile?.brand, let entries = args["entries"] as? [Any] {
            args["entries"] = entries.map { entry -> Any in
                guard let entry = entry as? [String: Any] else { return entry }
                return brand.filling(entry, font: brand.headingFont)
            }
        }
        return apply(try TextTools.addTexts(editor.agentProjectState, args, measure: TextLayout.measure), to: editor)
    }

    func updateText(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        apply(try TextTools.updateText(editor.agentProjectState, args, measure: TextLayout.measure), to: editor)
    }
}
