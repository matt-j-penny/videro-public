import Foundation

/// The rules of an API-key chat's tool loop over its messages: which tool calls still need results,
/// how a cancelled call is closed off, and what the provider is sent.
public enum AgentConversation {
    /// Whether a streamed block is whole enough to keep and send back.
    public static func isComplete(_ block: AgentContentBlock) -> Bool {
        switch block {
        case .thinking(_, let signature):
            !signature.isEmpty
        case .redactedThinking(let data):
            !data.isEmpty
        case .openAIReasoning(_, let encryptedContent, _, _):
            !encryptedContent.isEmpty
        case .text(let text):
            !text.isEmpty
        case .toolUse, .toolResult:
            true
        }
    }

    /// Drops the partial blocks of an assistant turn, and the turn itself when nothing is left.
    public static func dropIncompleteBlocks(ofAssistant id: UUID, in messages: inout [AgentMessage]) {
        guard let index = messages.firstIndex(where: { $0.id == id && $0.role == .assistant }) else { return }
        messages[index].blocks.removeAll { !isComplete($0) }
        if messages[index].blocks.isEmpty { messages.remove(at: index) }
    }

    /// The assistant turn's tool calls that have no result yet.
    public static func pendingToolUses(ofAssistant id: UUID, in messages: [AgentMessage]) -> [(id: String, name: String, inputJSON: String)] {
        guard let index = messages.firstIndex(where: { $0.id == id && $0.role == .assistant }) else { return [] }
        let resolved = resolvedToolUseIds(afterAssistantAt: index, in: messages)
        return messages[index].blocks.compactMap {
            if case let .toolUse(id, name, input) = $0, !resolved.contains(id) { return (id, name, input) }
            return nil
        }
    }

    /// Gives every tool call without a result an error result, so the provider accepts the conversation.
    public static func resolveOrphanToolUses(in messages: inout [AgentMessage], reason: String = "Cancelled") {
        var i = 0
        while i < messages.count {
            defer { i += 1 }
            guard messages[i].role == .assistant else { continue }
            let toolUseIds: [String] = messages[i].blocks.compactMap {
                if case let .toolUse(id, _, _) = $0 { return id }
                return nil
            }
            guard !toolUseIds.isEmpty else { continue }

            let next = nextNonSystemIndex(after: i, in: messages)
            let nextIsToolResult = next < messages.count
                && messages[next].role == .user
                && messages[next].blocks.contains(where: {
                    if case .toolResult = $0 { return true }
                    return false
                })
            let resolved = nextIsToolResult ? resolvedToolUseIds(afterAssistantAt: i, in: messages) : []
            let orphans = toolUseIds.filter { !resolved.contains($0) }
            guard !orphans.isEmpty else { continue }

            let synthetic: [AgentContentBlock] = orphans.map {
                .toolResult(toolUseId: $0, content: [.text(reason)], isError: true)
            }
            if nextIsToolResult {
                messages[next].blocks.insert(contentsOf: synthetic, at: 0)
            } else {
                messages.insert(AgentMessage(role: .user, blocks: synthetic), at: next)
            }
        }
    }

    /// The conversation as the provider reads it; `prefix` adds a user message's mention context ahead of its text.
    public static func requestMessages(
        _ messages: [AgentMessage],
        prefix: (AgentMessage) -> [AgentRequestBlock] = { _ in [] }
    ) -> [AgentRequestMessage] {
        messages.compactMap { message in
            guard message.role != .system else { return nil }
            var content = message.blocks.map(AgentRequestBlock.content)
            if message.role == .user { content.insert(contentsOf: prefix(message), at: 0) }
            guard !content.isEmpty else { return nil }
            return AgentRequestMessage(role: message.role == .user ? .user : .assistant, content: content)
        }
    }

    /// A tool call's arguments; anything but a JSON object reads as no arguments.
    public static func arguments(_ inputJSON: String) -> [String: Any] {
        guard let data = inputJSON.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object
    }

    private static func nextNonSystemIndex(after index: Int, in messages: [AgentMessage]) -> Int {
        var next = index + 1
        while next < messages.count, messages[next].role == .system { next += 1 }
        return next
    }

    private static func resolvedToolUseIds(afterAssistantAt index: Int, in messages: [AgentMessage]) -> Set<String> {
        let next = nextNonSystemIndex(after: index, in: messages)
        guard next < messages.count, messages[next].role == .user else { return [] }
        return Set(messages[next].blocks.compactMap {
            if case let .toolResult(id, _, _) = $0 { return id }
            return nil
        })
    }
}
