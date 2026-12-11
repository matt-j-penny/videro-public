import Foundation

extension Notification.Name {
    static let agentAPIKeyChanged = Notification.Name("agentAPIKeyChanged")
}

extension AgentProvider {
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

extension AgentModel {
    var displayName: String {
        displayName { ClaudeCodeCLI.modelID(forAlias: $0) }
    }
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

extension AgentCredentialSnapshot {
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

struct AgentRequestContext: Equatable, Sendable {
    let conversationID: UUID
    let traceID: UUID
    let spanID: UUID
    let inputMessageID: UUID
    let outputMessageID: UUID
    let projectID: String?
    let editorSessionID: String?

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

extension AgentProvider {
    func parseSSE(
        bytes: URLSession.AsyncBytes,
        continuation: AsyncThrowingStream<AgentStreamEvent, Error>.Continuation
    ) async throws {
        var parser = AgentStreamParser(provider: self)
        for try await line in bytes.lines {
            try Task.checkCancellation()
            let hadUsage = parser.usage != nil
            for event in try parser.consume(line: line) { continuation.yield(event) }
            if !hadUsage, let usage = parser.usage { AgentUsageLog.record(usage) }
        }
        try parser.finish()
    }
}
