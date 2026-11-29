import Foundation

extension ToolExecutor {
    func manageMarkers(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        let change = try MarkerTools.change(editor.agentProjectState, args)
        do {
            let receipt = try editor.changeTimelineMarkers(
                creates: change.creates, updates: change.updates, deleteIds: change.deleteIds, actionName: change.actionName
            )
            return .ok(MarkerTools.reply(receipt))
        } catch {
            throw MarkerTools.refusal(error)
        }
    }
}
