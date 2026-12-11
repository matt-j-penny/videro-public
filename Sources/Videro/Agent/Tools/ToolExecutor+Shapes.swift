import Foundation

extension ToolExecutor {
    func updateShapes(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        let edit = try ShapeTools.updateShapes(editor.agentProjectState, args)
        guard edit.timeline != editor.timeline else {
            return .ok(agentJSONString(["status": "unchanged", "clipIds": edit.touched]) ?? "{}")
        }
        return apply(edit, to: editor)
    }
}
