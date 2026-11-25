import Foundation

/// Finds the user's installed Claude Code CLI. Videro never sees its sign-in; it only runs the tool.
enum ClaudeCodeCLI {
    private static let candidates: [String] = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            "\(home)/.local/bin/claude",
            "\(home)/.claude/local/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
            "\(home)/.npm-global/bin/claude",
        ]
    }()

    static var executableURL: URL? {
        candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map(URL.init(fileURLWithPath:))
    }

    static var isInstalled: Bool { executableURL != nil }

    /// What each `--model` alias pointed at when this was written; replaced by what Claude Code reports once it runs.
    private static let knownModelIDs = ["sonnet": "claude-sonnet-5", "opus": "claude-opus-5-5", "fable": "claude-fable-5-1"]

    private static func defaultsKey(_ alias: String) -> String { "claudeCode.modelID.\(alias)" }

    /// The model an alias currently resolves to, e.g. "claude-opus-5-5".
    static func modelID(forAlias alias: String, defaults: UserDefaults = .standard) -> String {
        defaults.string(forKey: defaultsKey(alias)) ?? knownModelIDs[alias] ?? alias
    }

    /// Claude Code moves its aliases to newer models over time; remember what it says each one is.
    static func recordModelID(_ id: String, forAlias alias: String, defaults: UserDefaults = .standard) {
        guard id.hasPrefix("claude-") else { return }
        defaults.set(id, forKey: defaultsKey(alias))
    }

    /// "claude-opus-5-5" → "Opus 5.5"; a trailing release date is dropped.
    static func modelName(forID id: String) -> String {
        var parts = id.split(separator: "-").map(String.init)
        if parts.first == "claude" { parts.removeFirst() }
        guard let family = parts.first else { return id }
        let version = parts.dropFirst().filter { $0.count <= 2 && Int($0) != nil }
        let name = family.prefix(1).uppercased() + family.dropFirst()
        return version.isEmpty ? name : "\(name) \(version.joined(separator: "."))"
    }
}

/// Remembers each chat's session in an outside agent tool, so follow-up messages continue the same conversation.
actor AgentCLISessions {
    static let claudeCode = AgentCLISessions()
    static let codex = AgentCLISessions()
    private var sessionIDs: [UUID: String] = [:]

    func sessionID(for conversation: UUID) -> String? { sessionIDs[conversation] }
    func set(_ sessionID: String, for conversation: UUID) { sessionIDs[conversation] = sessionID }
    func forget(_ conversation: UUID) { sessionIDs[conversation] = nil }
}

/// Runs the chat through Claude Code on the user's Claude subscription. Claude Code is the whole agent here:
/// it calls Videro's timeline tools itself through the local MCP server, so `tools` is unused and the
/// stream only ever ends the turn.
// ponytail: tool calls show as a line of text, not the tool cards API-key chats get. Cards would need
// Claude Code's tool calls bridged back into AgentService's own tool loop.
struct ClaudeCodeClient: AgentClient {
    let settings: AgentRunSettings

    static let mcpServerName = "videro"
    static let toolPrefix = "mcp__\(mcpServerName)__"
    /// Claude Code's own tools the chat may use without asking: the web, files, and the shell.
    static let builtInTools = ["WebFetch", "WebSearch", "Read", "Glob", "Grep", "Edit", "Write", "Bash"]

    func stream(
        system: String,
        tools: [AgentToolSchema],
        messages: [AgentRequestMessage],
        context: AgentRequestContext
    ) -> AsyncThrowingStream<AgentStreamEvent, Error> {
        makeAgentStream { continuation in
            try await run(system: system, messages: messages, context: context, continuation: continuation)
        }
    }

    private func run(
        system: String,
        messages: [AgentRequestMessage],
        context: AgentRequestContext,
        continuation: AsyncThrowingStream<AgentStreamEvent, Error>.Continuation
    ) async throws {
        guard let executable = ClaudeCodeCLI.executableURL else {
            throw AgentServiceError.upstream("Claude Code isn't installed. Install it from claude.com/claude-code, then try again.")
        }
        guard await MCPService.isEnabledPreference else {
            throw AgentServiceError.upstream("Claude Code edits the timeline through Videro's local MCP server, which is turned off. Turn it on in Settings, Agent.")
        }

        let resumeID = await AgentCLISessions.claudeCode.sessionID(for: context.conversationID)
        let input = try Self.inputLine(messages: messages, includeHistory: resumeID == nil)

        let process = Process()
        process.executableURL = executable
        process.arguments = Self.arguments(system: system, settings: settings, resumeID: resumeID)
        process.currentDirectoryURL = try Self.workingDirectory()
        var environment = ProcessInfo.processInfo.environment
        // Timeline reads can be long; let them through instead of being saved to a file Claude Code can't open here.
        environment["MAX_MCP_OUTPUT_TOKENS"] = "150000"
        environment["CLAUDECODE"] = nil
        environment["CLAUDE_CODE_ENTRYPOINT"] = nil
        process.environment = environment

        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        try process.run()
        try stdin.fileHandleForWriting.write(contentsOf: input)
        try stdin.fileHandleForWriting.close()

        var parser = ClaudeCodeStreamParser()
        try await withTaskCancellationHandler {
            for try await line in stdout.fileHandleForReading.bytes.lines {
                for event in parser.consume(line: line) { continuation.yield(event) }
            }
        } onCancel: {
            process.terminate()
        }
        process.waitUntilExit()
        try Task.checkCancellation()

        if let modelID = parser.modelID {
            ClaudeCodeCLI.recordModelID(modelID, forAlias: settings.model.claudeCodeModelAlias)
        }
        if let sessionID = parser.sessionID {
            await AgentCLISessions.claudeCode.set(sessionID, for: context.conversationID)
        }
        if let failure = parser.failure {
            // A session Claude Code no longer has shouldn't block the chat forever.
            if resumeID != nil { await AgentCLISessions.claudeCode.forget(context.conversationID) }
            throw Self.error(for: failure)
        }
        guard parser.sawResult else {
            let detail = String(data: stderr.fileHandleForReading.availableData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if resumeID != nil { await AgentCLISessions.claudeCode.forget(context.conversationID) }
            throw Self.error(for: detail.isEmpty ? "Claude Code stopped without replying (exit \(process.terminationStatus))." : detail)
        }
        continuation.yield(.messageStop(stopReason: .endTurn))
    }

    private static func error(for message: String) -> AgentServiceError {
        let lowered = message.lowercased()
        if lowered.contains("/login") || lowered.contains("not logged in") || lowered.contains("invalid api key") {
            return .upstream("Claude Code isn't signed in. Connect your Claude subscription in Settings, Agent, then try again.")
        }
        return .upstream(String(message.prefix(600)))
    }

    static func arguments(system: String, settings: AgentRunSettings, resumeID: String?) -> [String] {
        let mcpConfig: [String: Any] = [
            "mcpServers": [mcpServerName: ["type": "http", "url": "http://127.0.0.1:\(MCPService.port)/mcp"]],
        ]
        let mcpJSON = (try? JSONSerialization.data(withJSONObject: mcpConfig)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        var arguments = [
            "--print",
            "--output-format", "stream-json",
            "--input-format", "stream-json",
            "--verbose",
            "--include-partial-messages",
            // Every built-in tool, pre-approved because nothing can answer a prompt here. Still none of the
            // user's own Claude Code setup: no settings, hooks, or other tool servers.
            "--tools", "default",
            "--strict-mcp-config",
            "--mcp-config", mcpJSON,
            "--allowedTools", (["mcp__\(mcpServerName)"] + builtInTools).joined(separator: ","),
            "--setting-sources", "",
            "--system-prompt", system + "\n\nVidero's tools are available to you with the prefix \(toolPrefix), for example \(toolPrefix)get_timeline.",
            "--model", settings.model.claudeCodeModelAlias,
        ]
        if settings.model.supportedReasoningEfforts.contains(settings.reasoningEffort) {
            arguments += ["--effort", settings.reasoningEffort.rawValue]
        }
        if let resumeID { arguments += ["--resume", resumeID] }
        return arguments
    }

    /// A fixed, empty folder: Claude Code keeps this app's sessions together and finds no project files or instructions.
    private static func workingDirectory() throws -> URL {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Videro/ClaudeCode", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// The newest user message as one stream-json line. A chat Claude Code has no session for
    /// (first message, or after a relaunch) also carries the earlier conversation as text.
    static func inputLine(messages: [AgentRequestMessage], includeHistory: Bool) throws -> Data {
        guard let lastUserIndex = messages.lastIndex(where: { $0.role == .user && !text(of: $0).isEmpty }) else {
            throw AgentServiceError.upstream("The agent request has no user message.")
        }
        var content: [[String: Any]] = []
        if includeHistory {
            let history = messages[..<lastUserIndex].compactMap { message -> String? in
                let text = text(of: message)
                return text.isEmpty ? nil : "\(message.role == .user ? "User" : "Assistant"): \(text)"
            }
            if !history.isEmpty {
                content.append(["type": "text", "text": "Earlier in this conversation:\n\n" + history.joined(separator: "\n\n")])
            }
        }
        for block in messages[lastUserIndex].content {
            switch block {
            case .content(.text(let text)) where !text.isEmpty:
                content.append(["type": "text", "text": text])
            case .image(let base64, let mediaType):
                content.append(["type": "image", "source": ["type": "base64", "media_type": mediaType, "data": base64]])
            default:
                break
            }
        }
        let line: [String: Any] = ["type": "user", "message": ["role": "user", "content": content]]
        return try JSONSerialization.data(withJSONObject: line) + Data("\n".utf8)
    }

    static func text(of message: AgentRequestMessage) -> String {
        message.content.compactMap { block -> String? in
            if case .content(.text(let text)) = block { return text }
            return nil
        }.joined(separator: "\n")
    }
}

/// Turns Claude Code's stream-json lines into chat events.
struct ClaudeCodeStreamParser {
    private(set) var sessionID: String?
    /// The exact model Claude Code says it is running.
    private(set) var modelID: String?
    private(set) var failure: String?
    private(set) var sawResult = false
    private var wroteText = false
    /// A tool line is its own paragraph; the break after it is owed by whatever comes next.
    private var owesBreakAfterToolLine = false

    mutating func consume(line: String) -> [AgentStreamEvent] {
        guard let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String else { return [] }
        if let id = object["session_id"] as? String { sessionID = id }

        switch type {
        case "system":
            if object["subtype"] as? String == "init", let model = object["model"] as? String { modelID = model }
            return []
        case "stream_event":
            guard let event = object["event"] as? [String: Any], let kind = event["type"] as? String else { return [] }
            if kind == "content_block_delta",
               let delta = event["delta"] as? [String: Any],
               delta["type"] as? String == "text_delta",
               var text = delta["text"] as? String, !text.isEmpty {
                if owesBreakAfterToolLine {
                    text = String(text.drop(while: \.isNewline))
                    guard !text.isEmpty else { return [] }
                    text = "\n\n" + text
                    owesBreakAfterToolLine = false
                }
                wroteText = true
                return [.textDelta(text)]
            }
            if kind == "content_block_start",
               let block = event["content_block"] as? [String: Any],
               block["type"] as? String == "tool_use",
               let name = block["name"] as? String {
                let tool = name.hasPrefix(ClaudeCodeClient.toolPrefix)
                    ? String(name.dropFirst(ClaudeCodeClient.toolPrefix.count))
                    : name
                let lead = wroteText ? "\n\n" : ""
                wroteText = true
                owesBreakAfterToolLine = true
                return [.textDelta(lead + AgentToolLine.markdown(tool: tool))]
            }
            return []
        case "result":
            sawResult = true
            if object["is_error"] as? Bool == true {
                failure = (object["result"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    ?? "Claude Code reported an error (\(object["subtype"] as? String ?? "unknown"))."
            }
            return []
        default:
            return []
        }
    }
}
