import Foundation

extension ToolExecutor {
    func currentIdUniverse(_ editor: EditorViewModel) -> Set<String> {
        AgentIds.universe(editor.agentProjectState)
    }

    /// Rewrites known UUIDs in result text to their shortest unique prefixes. Uses `alsoKnown` to include recently removed ids.
    func shorteningIds(in result: ToolResult, editor: EditorViewModel, alsoKnown: Set<String> = []) async -> ToolResult {
        guard result.content.contains(where: { block in
            if case .text = block { return true }
            return false
        }) else { return result }

        let universe = currentIdUniverse(editor).union(alsoKnown)
        guard !universe.isEmpty else { return result }
        return await Task.detached(priority: .utility) {
            AgentIds.shortening(result, universe: universe)
        }.value
    }

    func expandingIdPrefixes(in args: [String: Any], editor: EditorViewModel) throws -> [String: Any] {
        try AgentIds.expandingPrefixes(in: args, universe: currentIdUniverse(editor))
    }
}
