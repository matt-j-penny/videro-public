import Foundation

public enum AgentProvider: String, CaseIterable, Codable, Sendable {
    case anthropic
    case openAI
    /// The user's installed Claude Code, signed in with their Claude subscription. No API key.
    case claudeCode
    /// OpenAI's Codex, signed in with the user's ChatGPT subscription. No API key.
    case codex

    public var displayName: String {
        switch self {
        case .anthropic: "Anthropic"
        case .openAI: "OpenAI"
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        }
    }

    /// Providers reached with an API key the user pastes into Settings.
    public static let apiKeyProviders: [AgentProvider] = [.anthropic, .openAI]

    /// Where an API-key chat streams from.
    public var endpoint: String? {
        switch self {
        case .anthropic: "https://api.anthropic.com/v1/messages"
        case .openAI: "https://api.openai.com/v1/responses"
        case .claudeCode, .codex: nil
        }
    }

    /// The HTTP headers of an API-key request.
    public func headers(apiKey: String) -> [String: String] {
        var headers = ["content-type": "application/json", "accept": "text/event-stream"]
        switch self {
        case .anthropic:
            headers["x-api-key"] = apiKey
            headers["anthropic-version"] = "2023-06-01"
        case .openAI:
            headers["Authorization"] = "Bearer \(apiKey)"
        case .claudeCode, .codex:
            break
        }
        return headers
    }
}

public enum AgentReasoningEffort: String, CaseIterable, Codable, Sendable {
    case none
    case minimal
    case low
    case medium
    case high
    case xHigh = "xhigh"
    case max

    public var labelKey: String {
        switch self {
        case .none: L10n.key("None")
        case .minimal: L10n.key("Minimal")
        case .low: L10n.key("Low")
        case .medium: L10n.key("Medium")
        case .high: L10n.key("High")
        case .xHigh: L10n.key("X High")
        case .max: L10n.key("Max")
        }
    }
}

public enum AgentModel: String, CaseIterable, Codable, Sendable {
    case sonnet5 = "claude-sonnet-5"
    case opus5 = "claude-opus-5"
    case fable5 = "claude-fable-5"
    case luna = "gpt-5.6-luna"
    case terra = "gpt-5.6-terra"
    case sol = "gpt-5.6-sol"
    case claudeCodeSonnet = "claude-code-sonnet"
    case claudeCodeOpus = "claude-code-opus"
    case claudeCodeFable = "claude-code-fable"
    case codexSol = "codex-gpt-6.2-sol"
    case codexAstra = "codex-gpt-6.2-astra"
    case codexTerra = "codex-gpt-6.1-terra"

    public static let defaultModel: AgentModel = .terra

    /// The menu name; a Claude Code model names the real model behind its alias, e.g. "Opus 5.5 · Claude Code".
    public func displayName(claudeCodeModelID: (String) -> String) -> String {
        switch self {
        case .sonnet5: "Sonnet 5"
        case .opus5: "Opus 5"
        case .fable5: "Fable 5"
        case .luna: "GPT-5.6 Luna"
        case .terra: "GPT-5.6 Terra"
        case .sol: "GPT-5.6 Sol"
        case .claudeCodeSonnet, .claudeCodeOpus, .claudeCodeFable:
            ClaudeCode.modelName(forID: claudeCodeModelID(claudeCodeModelAlias)) + " · Claude Code"
        case .codexSol: "GPT-6.2 Sol · Codex"
        case .codexAstra: "GPT-6.2 Astra · Codex"
        case .codexTerra: "GPT-6.1 Terra · Codex"
        }
    }

    public var provider: AgentProvider {
        switch self {
        case .sonnet5, .opus5, .fable5: .anthropic
        case .luna, .terra, .sol: .openAI
        case .claudeCodeSonnet, .claudeCodeOpus, .claudeCodeFable: .claudeCode
        case .codexSol, .codexAstra, .codexTerra: .codex
        }
    }

    /// The model name Codex's `-m` flag takes.
    // ponytail: a fixed list; Codex keeps its current one in ~/.codex/models_cache.json if this goes stale.
    public var codexModelID: String {
        switch self {
        case .codexAstra: "gpt-6.2-astra"
        case .codexTerra: "gpt-6.1-terra"
        default: "gpt-6.2-sol"
        }
    }

    /// The model name Claude Code's `--model` flag takes.
    public var claudeCodeModelAlias: String {
        switch self {
        case .claudeCodeOpus: "opus"
        case .claudeCodeFable: "fable"
        default: "sonnet"
        }
    }

    public var maxOutputTokens: Int { 64_000 }

    public static func persisted(_ rawValue: String) -> AgentModel? {
        rawValue == "claude-opus-4-8" ? .opus5 : AgentModel(rawValue: rawValue)
    }

    public var supportedReasoningEfforts: [AgentReasoningEffort] {
        switch provider {
        case .anthropic, .claudeCode, .codex:
            [.low, .medium, .high, .xHigh, .max]
        case .openAI:
            AgentReasoningEffort.allCases
        }
    }
}

extension AgentModel: Identifiable {
    public var id: String { rawValue }
}

public struct AgentRunSettings: Equatable, Sendable {
    public let model: AgentModel
    public let reasoningEffort: AgentReasoningEffort

    public init(model: AgentModel, reasoningEffort: AgentReasoningEffort) {
        self.model = model
        self.reasoningEffort = reasoningEffort
    }

    public func requestBody(
        system: String,
        tools: [AgentToolSchema],
        messages: [AgentRequestMessage]
    ) -> [String: Any] {
        switch model.provider {
        case .anthropic, .claudeCode:
            AnthropicRequestBody.build(
                model: model,
                reasoningEffort: reasoningEffort,
                system: system,
                tools: tools,
                messages: messages
            )
        case .openAI, .codex:
            OpenAIRequestBody.build(
                model: model,
                reasoningEffort: reasoningEffort,
                system: system,
                tools: tools,
                messages: messages
            )
        }
    }
}

public enum AgentRoute: Equatable, Sendable {
    case direct
    case claudeCode
    case codex
    case unavailable
}

public enum AgentRouting {
    public static func route(
        model: AgentModel,
        credentials: AgentCredentialSnapshot
    ) -> AgentRoute {
        if model.provider == .claudeCode {
            return credentials.isSignedIn(.claudeCode) ? .claudeCode : .unavailable
        }
        if model.provider == .codex {
            return credentials.isSignedIn(.codex) ? .codex : .unavailable
        }
        return credentials[model.provider].isEmpty ? .unavailable : .direct
    }
}

public struct AgentCredentialSnapshot: Equatable, Sendable {
    private let apiKeys: [AgentProvider: String]
    private let signedInSubscriptions: Set<AgentProvider>

    public init(_ apiKeys: [AgentProvider: String] = [:], signedInSubscriptions: Set<AgentProvider> = []) {
        self.apiKeys = apiKeys
        self.signedInSubscriptions = signedInSubscriptions
    }

    public subscript(provider: AgentProvider) -> String {
        apiKeys[provider, default: ""]
    }

    public func isSignedIn(_ provider: AgentProvider) -> Bool {
        signedInSubscriptions.contains(provider)
    }
}
