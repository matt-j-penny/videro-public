import Foundation

/// What a subscription agent can reach when Videro runs it for a chat.
struct AgentToolReport: Equatable, Sendable {
    let servers: [AgentToolServer]
    let builtInTools: [String]
    /// False when Videro runs the agent without the user's own tool servers.
    let includesUserServers: Bool
}

struct AgentToolServer: Equatable, Sendable, Identifiable {
    enum Status: Equatable, Sendable {
        case connected
        /// In the agent's own settings; the agent starts it with each chat.
        case configured
        case disabled
        case needsSignIn
        case connecting
        case notConnected(detail: String?)
    }

    let name: String
    let status: Status
    /// Empty when the agent doesn't report the server's tools.
    let tools: [String]

    var id: String { name }
    var isVidero: Bool { name == ClaudeCode.mcpServerName }
}

enum AgentToolCheckError: Error {
    case agentNotInstalled
    case noResponse
    case timedOut
}

enum AgentToolCheck {
    private static let timeout = Duration.seconds(20)

    /// Starts Claude Code exactly as a chat does and asks it for its tool servers. No message is sent, so no model runs.
    @concurrent
    static func claudeCode() async throws -> AgentToolReport {
        try await withTimeout {
            let line = try await claudeCodeMCPStatusLine()
            guard let servers = claudeCodeServers(fromStatusLine: line) else { throw AgentToolCheckError.noResponse }
            return AgentToolReport(servers: servers, builtInTools: ClaudeCode.builtInTools, includesUserServers: false)
        }
    }

    /// Codex loads the user's own tool servers next to Videro's, so its report lists both.
    // ponytail: `codex mcp list` reads Codex's config without starting servers; their tools and health stay unknown.
    @concurrent
    static func codex(videro: AgentToolServer) async throws -> AgentToolReport {
        try await withTimeout {
            guard let executable = CodexCLI.executableURL else { throw AgentToolCheckError.agentNotInstalled }
            let list = try await output(of: executable, arguments: ["mcp", "list", "--json"])
            let servers = try codexServers(fromList: list)
            return AgentToolReport(servers: [videro] + servers, builtInTools: [], includesUserServers: true)
        }
    }

    static func viderosServer(isRunning: Bool, tools: [String]) -> AgentToolServer {
        AgentToolServer(
            name: ClaudeCode.mcpServerName,
            status: isRunning ? .connected : .notConnected(detail: nil),
            tools: isRunning ? tools : []
        )
    }

    // MARK: - Claude Code

    static func controlRequest(_ subtype: String) -> Data {
        Data(#"{"type":"control_request","request_id":"\#(subtype)","request":{"subtype":"\#(subtype)"}}"#.utf8) + Data("\n".utf8)
    }

    /// The servers in an `mcp_status` control response line; nil for any other line.
    static func claudeCodeServers(fromStatusLine line: String) -> [AgentToolServer]? {
        guard let response = ClaudeControlLine.response(in: line, id: "mcp_status"),
              let servers = response.response?.mcpServers else { return nil }
        return servers.map { server in
            let status: AgentToolServer.Status = switch server.status {
            case "connected": .connected
            case "pending": .connecting
            case "needs-auth": .needsSignIn
            case "disabled": .disabled
            default: .notConnected(detail: server.error)
            }
            return AgentToolServer(name: server.name, status: status, tools: server.tools?.map(\.name) ?? [])
        }
    }

    @concurrent
    private static func claudeCodeMCPStatusLine() async throws -> String {
        guard let executable = ClaudeCodeCLI.executableURL else { throw AgentToolCheckError.agentNotInstalled }
        let process = Process()
        process.executableURL = executable
        process.arguments = ClaudeCodeClient.arguments(
            system: "", settings: AgentRunSettings(model: .claudeCodeSonnet, reasoningEffort: .medium), resumeID: nil
        )
        process.currentDirectoryURL = try ClaudeCodeClient.workingDirectory()
        process.environment = ClaudeCode.environment(ProcessInfo.processInfo.environment)
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice

        try process.run()
        defer { process.terminate() }
        return try await withTaskCancellationHandler {
            var lines = stdout.fileHandleForReading.bytes.lines.makeAsyncIterator()
            func send(_ subtype: String) async throws -> String {
                try stdin.fileHandleForWriting.write(contentsOf: controlRequest(subtype))
                while let line = try await lines.next() {
                    guard let response = ClaudeControlLine.response(in: line, id: subtype) else { continue }
                    guard response.subtype == "success" else { throw AgentToolCheckError.noResponse }
                    return line
                }
                throw AgentToolCheckError.noResponse
            }
            // Claude Code connects its tool servers while it initializes, so the status that follows is settled.
            _ = try await send("initialize")
            return try await send("mcp_status")
        } onCancel: {
            process.terminate()
        }
    }

    // MARK: - Codex

    static func codexServers(fromList data: Data) throws -> [AgentToolServer] {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode([CodexListedServer].self, from: data)
            // Videro passes its own server to each chat, replacing any the user set up with the same name.
            .filter { $0.name != ClaudeCode.mcpServerName }
            .map { server in
                let status: AgentToolServer.Status = if !server.enabled {
                    .disabled
                } else if server.authStatus == "not_logged_in" {
                    .needsSignIn
                } else {
                    .configured
                }
                return AgentToolServer(name: server.name, status: status, tools: [])
            }
    }

    // MARK: - Process helpers

    @concurrent
    private static func output(of executable: URL, arguments: [String]) async throws -> Data {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let stdout = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        try process.run()
        return try await withTaskCancellationHandler {
            let data = try stdout.fileHandleForReading.readToEnd() ?? Data()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw AgentToolCheckError.noResponse }
            return data
        } onCancel: {
            process.terminate()
        }
    }

    private static func withTimeout<T: Sendable>(
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask(operation: operation)
            group.addTask {
                try await Task.sleep(for: timeout)
                throw AgentToolCheckError.timedOut
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }
}

private struct ClaudeControlLine: Decodable {
    struct Response: Decodable {
        let subtype: String
        let requestId: String
        let response: Payload?
    }

    struct Payload: Decodable {
        let mcpServers: [Server]?
    }

    struct Server: Decodable {
        struct Tool: Decodable { let name: String }
        let name: String
        let status: String
        let error: String?
        let tools: [Tool]?
    }

    let type: String
    let response: Response?

    static func response(in line: String, id: String) -> Response? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let decoded = try? decoder.decode(ClaudeControlLine.self, from: Data(line.utf8)),
              decoded.type == "control_response",
              decoded.response?.requestId == id else { return nil }
        return decoded.response
    }
}

private struct CodexListedServer: Decodable {
    let name: String
    let enabled: Bool
    let authStatus: String?
}
