import Foundation

public enum AgentStopReason: String, Sendable {
    case endTurn = "end_turn"
    case toolUse = "tool_use"
    case maxTokens = "max_tokens"
    case stopSequence = "stop_sequence"
    case pauseTurn = "pause_turn"
    case refusal = "refusal"
    case other
}

public struct AgentRequestMessage: Sendable {
    public enum Role: String, Sendable { case user, assistant }
    public let role: Role
    public let content: [AgentRequestBlock]

    public init(role: Role, content: [AgentRequestBlock]) {
        self.role = role
        self.content = content
    }

    /// The message's text blocks, joined.
    public var text: String {
        content.compactMap { block -> String? in
            if case .content(.text(let text)) = block { return text }
            return nil
        }.joined(separator: "\n")
    }
}

public enum AgentRequestBlock: Sendable {
    case content(AgentContentBlock)
    case image(base64: String, mediaType: String)
}

public struct AgentToolSchema: @unchecked Sendable {
    public let name: String
    public let description: String
    public let inputSchema: [String: Any]

    public init(name: String, description: String, inputSchema: [String: Any]) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
    }
}

public enum AgentStreamEvent: Equatable, Sendable {
    case thinkingDelta(String)
    case thinkingSignature(String)
    case redactedThinking(String)
    case reasoningSummaryDelta(String)
    case reasoningComplete(itemID: String?, summary: String, encryptedContent: String)
    case textDelta(String)
    case toolUseComplete(id: String, name: String, inputJSON: String)
    case messageStop(stopReason: AgentStopReason)
}

public enum AgentClientTransportError: LocalizedError {
    case missingAPIKey(AgentProvider)
    case httpError(provider: AgentProvider, status: Int, body: String)
    case streamError(provider: AgentProvider, message: String)

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey(let provider):
            "No \(provider.displayName) API key is set."
        case .httpError(let provider, let status, let body):
            "\(provider.displayName) API error (\(status)): \(body.prefix(500))"
        case .streamError(let provider, let message):
            "\(provider.displayName) stream error: \(message)"
        }
    }
}

/// Turns one provider's server-sent event lines into stream events.
public struct AgentStreamParser {
    private var anthropic = AnthropicStreamParser()
    private var openAI = OpenAIStreamParser()
    private let provider: AgentProvider

    public init(provider: AgentProvider) {
        self.provider = provider
    }

    /// Token usage the provider reported when the message started, if any.
    public var usage: [String: Any]? { anthropic.usage }

    public mutating func consume(line: String) throws -> [AgentStreamEvent] {
        switch provider {
        case .anthropic, .claudeCode: try anthropic.consume(line: line)
        case .openAI, .codex: try openAI.consume(line: line)
        }
    }

    /// Throws when the stream ended without the provider saying it was done.
    public func finish() throws {
        switch provider {
        case .anthropic, .claudeCode: break
        case .openAI, .codex: try openAI.finish()
        }
    }
}
