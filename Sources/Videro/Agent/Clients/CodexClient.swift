import Foundation

/// Finds OpenAI's Codex CLI: the copy inside the ChatGPT app, or one the user installed themselves.
/// It is signed in with the user's ChatGPT account; Videro never sees that sign-in.
enum CodexCLI {
    private static let candidates: [String] = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
            "\(home)/.local/bin/codex",
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
            "\(home)/.npm-global/bin/codex",
        ]
    }()

    static var executableURL: URL? {
        candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map(URL.init(fileURLWithPath:))
    }

    static var isInstalled: Bool { executableURL != nil }
}

/// Runs the chat through Codex on the user's ChatGPT subscription. Like `ClaudeCodeClient`, Codex is the
/// whole agent: it calls Videro's timeline tools itself through the local MCP server.
// ponytail: Codex reports each reply when it is finished, not word by word, and it loads the user's own
// Codex settings (other tool servers, a read-only shell). Tool calls show as a line of text.
struct CodexClient: AgentClient {
    let settings: AgentRunSettings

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
        guard let executable = CodexCLI.executableURL else {
            throw AgentServiceError.upstream("Codex isn't installed. Install the ChatGPT app or the Codex CLI, sign in, then try again.")
        }
        guard await MCPService.isEnabledPreference else {
            throw AgentServiceError.upstream("Codex edits the timeline through Videro's local MCP server, which is turned off. Turn it on in Settings, Agent.")
        }

        let threadID = await AgentCLISessions.codex.sessionID(for: context.conversationID)
        let prompt = try Self.prompt(messages: messages, includeHistory: threadID == nil)
        let workingDirectory = try Self.workingDirectory()
        let imageFiles = try Self.writeImages(from: messages, into: workingDirectory)
        defer { imageFiles.forEach { try? FileManager.default.removeItem(at: $0) } }

        let process = Process()
        process.executableURL = executable
        process.arguments = Self.arguments(
            system: system, settings: settings, threadID: threadID, imagePaths: imageFiles.map(\.path),
            editorSessionID: context.editorSessionID
        )
        process.currentDirectoryURL = workingDirectory

        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        try process.run()
        try stdin.fileHandleForWriting.write(contentsOf: Data(prompt.utf8))
        try stdin.fileHandleForWriting.close()

        var parser = CodexStreamParser()
        try await withTaskCancellationHandler {
            for try await line in stdout.fileHandleForReading.bytes.lines {
                for event in parser.consume(line: line) { continuation.yield(event) }
            }
        } onCancel: {
            process.terminate()
        }
        process.waitUntilExit()
        try Task.checkCancellation()

        if let id = parser.threadID {
            await AgentCLISessions.codex.set(id, for: context.conversationID)
        }
        if let failure = parser.failure {
            if threadID != nil { await AgentCLISessions.codex.forget(context.conversationID) }
            throw Self.error(for: failure)
        }
        guard parser.sawTurnEnd else {
            let detail = String(data: stderr.fileHandleForReading.availableData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if threadID != nil { await AgentCLISessions.codex.forget(context.conversationID) }
            throw Self.error(for: detail.isEmpty ? "Codex stopped without replying (exit \(process.terminationStatus))." : detail)
        }
        continuation.yield(.messageStop(stopReason: .endTurn))
    }

    private static func error(for message: String) -> AgentServiceError {
        if Codex.isSignedOut(message) {
            return .upstream("Codex isn't signed in. Open the ChatGPT app and sign in, or run `codex login` in Terminal, then try again.")
        }
        return .upstream(String(message.prefix(600)))
    }

    static func arguments(
        system: String, settings: AgentRunSettings, threadID: String?, imagePaths: [String], editorSessionID: String?
    ) -> [String] {
        Codex.arguments(
            system: system, settings: settings, threadID: threadID, imagePaths: imagePaths,
            mcpURL: MCPService.url(editorSessionID: editorSessionID)
        )
    }

    private static func workingDirectory() throws -> URL {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Videro/Codex", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    static func prompt(messages: [AgentRequestMessage], includeHistory: Bool) throws -> String {
        guard let prompt = Codex.prompt(messages: messages, includeHistory: includeHistory) else {
            throw AgentServiceError.upstream("The agent request has no user message.")
        }
        return prompt
    }

    /// Codex takes attached images as files.
    private static func writeImages(from messages: [AgentRequestMessage], into directory: URL) throws -> [URL] {
        guard let last = messages.last(where: { $0.role == .user }) else { return [] }
        return try last.content.compactMap { block -> URL? in
            guard case .image(let base64, let mediaType) = block, let data = Data(base64Encoded: base64) else { return nil }
            let ext = mediaType.hasSuffix("jpeg") || mediaType.hasSuffix("jpg") ? "jpg" : "png"
            let url = directory.appendingPathComponent("attachment-\(UUID().uuidString).\(ext)")
            try data.write(to: url)
            return url
        }
    }
}
