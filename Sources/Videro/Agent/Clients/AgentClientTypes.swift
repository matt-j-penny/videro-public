import Foundation

extension Notification.Name {
    static let agentAPIKeyChanged = Notification.Name("agentAPIKeyChanged")
}

enum AgentProvider: String, CaseIterable, Sendable {
    case anthropic
    case openAI
    /// The user's installed Claude Code, signed in with their Claude subscription. No API key.
    case claudeCode
    /// OpenAI's Codex, signed in with the user's ChatGPT subscription. No API key.
    case codex

    var displayName: String {
        switch self {
        case .anthropic: "Anthropic"
        case .openAI: "OpenAI"
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        }
    }

    /// Providers reached with an API key the user pastes into Settings.
    static let apiKeyProviders: [AgentProvider] = [.anthropic, .openAI]

    private var credentialStorage: (account: String, environment: String)? {
        switch self {
        case .anthropic: ("anthropic-api-key", "ANTHROPIC_API_KEY")
        case .openAI: ("openai-api-key", "OPENAI_API_KEY")
        case .claudeCode, .codex: nil
        }
    }

    fileprivate var storedAPIKey: String {
        guard let credentialStorage else { return "" }
        #if DEBUG
        let environmentValue = ProcessInfo.processInfo.environment[credentialStorage.environment]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !environmentValue.isEmpty { return environmentValue }
        #endif
        return KeychainStore.load(account: credentialStorage.account) ?? ""
    }

    @concurrent
    func loadAPIKey() async -> String {
        storedAPIKey
    }

    @concurrent
    func setAPIKey(_ key: String?) async {
        guard let credentialStorage else { return }
        if let key {
            KeychainStore.save(key, account: credentialStorage.account)
        } else {
            KeychainStore.delete(account: credentialStorage.account)
        }
        NotificationCenter.default.post(name: .agentAPIKeyChanged, object: rawValue)
    }
}

enum AgentReasoningEffort: String, CaseIterable, Sendable {
    case none
    case minimal
    case low
    case medium
    case high
    case xHigh = "xhigh"
    case max

    var labelKey: String {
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

enum AgentModel: String, CaseIterable, Codable, Sendable {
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

    static let defaultModel: AgentModel = .terra

    var displayName: String {
        switch self {
        case .sonnet5: "Sonnet 5"
        case .opus5: "Opus 5"
        case .fable5: "Fable 5"
        case .luna: "GPT-5.6 Luna"
        case .terra: "GPT-5.6 Terra"
        case .sol: "GPT-5.6 Sol"
        case .claudeCodeSonnet, .claudeCodeOpus, .claudeCodeFable:
            // The real model behind the alias, so the menu says "Opus 5.5" and not just "Opus".
            ClaudeCodeCLI.modelName(forID: ClaudeCodeCLI.modelID(forAlias: claudeCodeModelAlias)) + " · Claude Code"
        case .codexSol: "GPT-6.2 Sol · Codex"
        case .codexAstra: "GPT-6.2 Astra · Codex"
        case .codexTerra: "GPT-6.1 Terra · Codex"
        }
    }

    var provider: AgentProvider {
        switch self {
        case .sonnet5, .opus5, .fable5: .anthropic
        case .luna, .terra, .sol: .openAI
        case .claudeCodeSonnet, .claudeCodeOpus, .claudeCodeFable: .claudeCode
        case .codexSol, .codexAstra, .codexTerra: .codex
        }
    }

    /// The model name Codex's `-m` flag takes.
    // ponytail: a fixed list; Codex keeps its current one in ~/.codex/models_cache.json if this goes stale.
    var codexModelID: String {
        switch self {
        case .codexAstra: "gpt-6.2-astra"
        case .codexTerra: "gpt-6.1-terra"
        default: "gpt-6.2-sol"
        }
    }

    /// The model name Claude Code's `--model` flag takes.
    var claudeCodeModelAlias: String {
        switch self {
        case .claudeCodeOpus: "opus"
        case .claudeCodeFable: "fable"
        default: "sonnet"
        }
    }

    var maxOutputTokens: Int { 64_000 }

    var requiresPaidHostedPlan: Bool {
        self == .fable5 || self == .sol
    }

    static func persisted(_ rawValue: String) -> AgentModel? {
        rawValue == "claude-opus-4-8" ? .opus5 : AgentModel(rawValue: rawValue)
    }

    var supportedReasoningEfforts: [AgentReasoningEffort] {
        switch provider {
        case .anthropic, .claudeCode, .codex:
            [.low, .medium, .high, .xHigh, .max]
        case .openAI:
            AgentReasoningEffort.allCases
        }
    }

}

extension AgentModel: Identifiable {
    var id: String { rawValue }
}

struct AgentRunSettings: Equatable, Sendable {
    let model: AgentModel
    let reasoningEffort: AgentReasoningEffort
}

enum AgentReasoningPreferences {
    static func effort(for model: AgentModel, defaults: UserDefaults) -> AgentReasoningEffort {
        guard let rawValue = defaults.string(forKey: key("effort", model: model)),
              let effort = AgentReasoningEffort(rawValue: rawValue),
              model.supportedReasoningEfforts.contains(effort)
        else { return .medium }
        return effort
    }

    static func set(_ effort: AgentReasoningEffort, for model: AgentModel, defaults: UserDefaults) {
        defaults.set(effort.rawValue, forKey: key("effort", model: model))
    }

    private static func key(_ setting: String, model: AgentModel) -> String {
        "agentReasoning.\(setting).\(model.rawValue)"
    }
}

enum AgentRoute: Equatable, Sendable {
    case direct
    case hosted
    case claudeCode
    case codex
    case unavailable
}

enum AgentRouting {
    static func route(
        model: AgentModel,
        credentials: AgentCredentialSnapshot,
        hasHostedCredits: Bool,
        hasPaidPlan: Bool
    ) -> AgentRoute {
        if model.provider == .claudeCode {
            return credentials.isSignedIn(.claudeCode) ? .claudeCode : .unavailable
        }
        if model.provider == .codex {
            return credentials.isSignedIn(.codex) ? .codex : .unavailable
        }
        if !credentials[model.provider].isEmpty { return .direct }
        if model.requiresPaidHostedPlan && !hasPaidPlan { return .unavailable }
        return hasHostedCredits ? .hosted : .unavailable
    }
}

struct AgentCredentialSnapshot: Equatable, Sendable {
    private let apiKeys: [AgentProvider: String]
    private let signedInSubscriptions: Set<AgentProvider>

    init(_ apiKeys: [AgentProvider: String] = [:], signedInSubscriptions: Set<AgentProvider> = []) {
        self.apiKeys = apiKeys
        self.signedInSubscriptions = signedInSubscriptions
    }

    subscript(provider: AgentProvider) -> String {
        apiKeys[provider, default: ""]
    }

    func isSignedIn(_ provider: AgentProvider) -> Bool {
        signedInSubscriptions.contains(provider)
    }

    @concurrent
    static func load() async -> AgentCredentialSnapshot {
        let signedIn = await loadSignedInSubscriptions()
        return AgentCredentialSnapshot(
            Dictionary(uniqueKeysWithValues: AgentProvider.allCases.map { ($0, $0.storedAPIKey) }),
            signedInSubscriptions: signedIn
        )
    }

    /// Subscription tools that are installed and signed in; an installed tool with an expired sign-in can't chat.
    @concurrent
    static func loadSignedInSubscriptions() async -> Set<AgentProvider> {
        async let claudeCode = AgentCLISignIn.isSignedIn(.claudeCode)
        async let codex = AgentCLISignIn.isSignedIn(.codex)
        var signedIn = Set<AgentProvider>()
        if await claudeCode { signedIn.insert(.claudeCode) }
        if await codex { signedIn.insert(.codex) }
        return signedIn
    }
}

struct AgentSubscriptionCLI: Sendable {
    let executable: URL?
    let statusArguments: [String]
    let loginArguments: [String]
    /// A shell command that installs the tool for this user, when its vendor ships one.
    let installCommand: String?
}

extension AgentProvider {
    var subscriptionCLI: AgentSubscriptionCLI? {
        switch self {
        case .claudeCode:
            AgentSubscriptionCLI(
                executable: ClaudeCodeCLI.executableURL,
                statusArguments: ["auth", "status"],
                loginArguments: ["auth", "login", "--claudeai"],
                installCommand: "set -o pipefail; curl -fsSL https://claude.ai/install.sh | bash"
            )
        case .codex:
            AgentSubscriptionCLI(
                executable: CodexCLI.executableURL,
                statusArguments: ["login", "status"],
                loginArguments: ["login"],
                installCommand: nil
            )
        case .anthropic, .openAI:
            nil
        }
    }
}

enum AgentCLISignIn {
    /// Both `claude auth status` and `codex login status` exit non-zero when signed out.
    @concurrent
    static func isSignedIn(_ provider: AgentProvider) async -> Bool {
        guard let cli = provider.subscriptionCLI else { return false }
        return await exitStatus(cli.executable, arguments: cli.statusArguments) == 0
    }

    /// Runs a tool to completion; nil when it can't start. Cancelling the task terminates it.
    @concurrent
    static func exitStatus(_ executable: URL?, arguments: [String]) async -> Int32? {
        guard let executable else { return nil }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        // `claude auth login` quits at once on a closed stdin; an open pipe keeps it waiting for the browser.
        process.standardInput = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { return continuation.resume(returning: nil) }
                process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
                do {
                    try process.run()
                    // A cancel that landed before launch found nothing running to terminate.
                    if Task.isCancelled { process.terminate() }
                } catch {
                    process.terminationHandler = nil
                    continuation.resume(returning: nil)
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}

/// The line a subscription chat writes for each tool call; the chat dims it and folds a run of them into one.
enum AgentToolLine {
    private static let prefix = "_Using ", suffix = "…_"

    static func markdown(tool: String) -> String { prefix + tool + suffix }

    static func tool(in line: String) -> String? {
        guard line.hasPrefix(prefix), line.hasSuffix(suffix), line.count > prefix.count + suffix.count else { return nil }
        return String(line.dropFirst(prefix.count).dropLast(suffix.count))
    }

    /// One line for a run of calls, in first-use order: "_Using Bash ×3, Read…_".
    static func markdown(tools: [String]) -> String {
        var order: [String] = []
        var counts: [String: Int] = [:]
        for tool in tools {
            if counts[tool] == nil { order.append(tool) }
            counts[tool, default: 0] += 1
        }
        let names = order.map { counts[$0] == 1 ? $0 : "\($0) ×\(counts[$0]!)" }
        return markdown(tool: names.joined(separator: ", "))
    }
}

enum AgentStopReason: String, Sendable {
    case endTurn = "end_turn"
    case toolUse = "tool_use"
    case maxTokens = "max_tokens"
    case stopSequence = "stop_sequence"
    case pauseTurn = "pause_turn"
    case refusal = "refusal"
    case other
}

struct AgentRequestMessage: Sendable {
    enum Role: String, Sendable { case user, assistant }
    let role: Role
    let content: [AgentRequestBlock]
}

enum AgentRequestBlock: Sendable {
    case content(AgentContentBlock)
    case image(base64: String, mediaType: String)
}

struct AgentToolSchema: @unchecked Sendable {
    let name: String
    let description: String
    let inputSchema: [String: Any]
}

struct AgentRequestContext: Equatable, Sendable {
    let conversationID: UUID
    let traceID: UUID
    let spanID: UUID
    let inputMessageID: UUID
    let outputMessageID: UUID
    let projectID: String?

    func apply(to request: inout URLRequest, telemetryEnabled: Bool) {
        request.setValue(conversationID.uuidString.lowercased(), forHTTPHeaderField: "X-Videro-Conversation-Id")
        request.setValue(traceID.uuidString.lowercased(), forHTTPHeaderField: "X-Videro-Trace-Id")
        request.setValue(spanID.uuidString.lowercased(), forHTTPHeaderField: "X-Videro-Span-Id")
        request.setValue(inputMessageID.uuidString.lowercased(), forHTTPHeaderField: "X-Videro-Input-Message-Id")
        request.setValue(outputMessageID.uuidString.lowercased(), forHTTPHeaderField: "X-Videro-Output-Message-Id")
        if let projectID, !projectID.isEmpty {
            request.setValue(projectID, forHTTPHeaderField: "X-Videro-Project-Id")
        }
        request.setValue(telemetryEnabled ? "1" : "0", forHTTPHeaderField: "X-Videro-Agent-Telemetry")
    }
}

enum AgentStreamEvent: Equatable, Sendable {
    case thinkingDelta(String)
    case thinkingSignature(String)
    case redactedThinking(String)
    case reasoningSummaryDelta(String)
    case reasoningComplete(itemID: String?, summary: String, encryptedContent: String)
    case textDelta(String)
    case toolUseComplete(id: String, name: String, inputJSON: String)
    case messageStop(stopReason: AgentStopReason)
}

enum AgentClientTransportError: LocalizedError {
    case missingAPIKey(AgentProvider)
    case httpError(provider: AgentProvider, status: Int, body: String)
    case streamError(provider: AgentProvider, message: String)

    var errorDescription: String? {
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

protocol AgentClient: Sendable {
    func stream(
        system: String,
        tools: [AgentToolSchema],
        messages: [AgentRequestMessage],
        context: AgentRequestContext
    ) -> AsyncThrowingStream<AgentStreamEvent, Error>
}

func makeAgentStream(
    _ operation: @escaping @Sendable (
        AsyncThrowingStream<AgentStreamEvent, Error>.Continuation
    ) async throws -> Void
) -> AsyncThrowingStream<AgentStreamEvent, Error> {
    AsyncThrowingStream { continuation in
        let task = Task {
            do {
                try await operation(continuation)
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in task.cancel() }
    }
}

enum AgentHTTP {
    static let streamIdleTimeout: TimeInterval = 600

    static func bytes(
        for request: URLRequest,
        makeError: (Int, String) -> any Error
    ) async throws -> URLSession.AsyncBytes {
        var request = request
        request.timeoutInterval = streamIdleTimeout
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let response = response as? HTTPURLResponse, response.statusCode >= 400 else {
            return bytes
        }
        var body = ""
        for try await line in bytes.lines { body += line + "\n" }
        throw makeError(response.statusCode, body)
    }
}

extension AgentRunSettings {
    func requestBody(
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

extension AgentProvider {
    func parseSSE(
        bytes: URLSession.AsyncBytes,
        continuation: AsyncThrowingStream<AgentStreamEvent, Error>.Continuation
    ) async throws {
        switch self {
        case .anthropic, .claudeCode:
            try await AnthropicSSE.parse(bytes: bytes, continuation: continuation)
        case .openAI, .codex:
            try await OpenAISSE.parse(bytes: bytes, continuation: continuation)
        }
    }
}
