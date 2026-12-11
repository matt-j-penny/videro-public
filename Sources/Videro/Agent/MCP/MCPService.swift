import Foundation
import MCP

/// HTTP adapter. Tool handling lives in `ToolExecutor`.
@Observable
@MainActor
final class MCPService {

    nonisolated static let port: UInt16 = 19789
    nonisolated static let editorQueryName = "editor"

    /// A chat that belongs to one editor names it, so its session never follows the frontmost project.
    nonisolated static func url(editorSessionID: String?) -> String {
        let base = "http://127.0.0.1:\(port)/mcp"
        return editorSessionID.map { "\(base)?\(editorQueryName)=\($0)" } ?? base
    }

    private static let enabledKey = "com.videro.app.mcp.enabled"

    static var isEnabledPreference: Bool {
        get {
            let defaults = UserDefaults.standard
            if defaults.object(forKey: enabledKey) == nil { return true }
            return defaults.bool(forKey: enabledKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: enabledKey)
        }
    }

    private(set) var isRunning: Bool = false

    @ObservationIgnored
    private let projectProvider: () -> VideoProject?
    @ObservationIgnored
    private var httpServer: MCPHTTPServer?

    init(projectProvider: @escaping () -> VideoProject?) {
        self.projectProvider = projectProvider
    }

    func start() {
        let httpServer = MCPHTTPServer(port: Self.port) { [self] editorSessionID in
            let toolExecutor = await makeSessionToolExecutor(editorSessionID: editorSessionID)
            let server = Server(
                name: "videro",
                version: "1.0.0",
                instructions: AgentInstructions.serverInstructions + AgentInstructions.toolsOnly + AgentInstructions.projectNavigation + AgentInstructions.skillDiscovery,
                capabilities: .init(tools: .init(listChanged: true))
            )
            await Self.registerTools(on: server, executor: toolExecutor)
            return MCPServerInstance(server: server) { clientInfo in
                await toolExecutor.setMCPClientInfo(MCPClientInfo(clientInfo))
            }
        }
        self.httpServer = httpServer
        Task { @MainActor [weak self] in
            do {
                try await httpServer.start()
                Log.mcp.notice("http server started port=\(Self.port)")
                self?.isRunning = true
            } catch {
                Log.mcp.error("http server failed to start: \(error.localizedDescription)")
                self?.isRunning = false
            }
        }
    }

    func makeSessionToolExecutor(editorSessionID: String? = nil) -> ToolExecutor {
        let executor = ToolExecutor(projectProvider: projectProvider)
        if let editorSessionID {
            executor.bindProject(AppState.shared.openProjects.first {
                $0.editorViewModel.editorSessionID == editorSessionID
            })
        }
        return executor
    }

    func stop() {
        if let server = httpServer {
            Task { await server.stop() }
        }
        httpServer = nil
        isRunning = false
        Log.mcp.notice("http server stopped")
    }

    nonisolated static func registerTools(on server: Server, executor: ToolExecutor) async {
        let tools: [Tool] = ToolDefinitions.mcpServer.map { def in
            Tool(name: def.name.rawValue, description: def.description, inputSchema: def.mcpSchemaValue)
        }

        await server.withMethodHandler(ListTools.self) { _ in
            .init(tools: tools)
        }

        await server.withMethodHandler(CallTool.self) { params in
            await dispatchCall(params, executor: executor)
        }
    }

    // Convert args on the main actor so the non-Sendable dict never crosses the hop.
    private static func dispatchCall(_ params: CallTool.Parameters, executor: ToolExecutor) async -> CallTool.Result {
        let args = ToolArgsBridge.argsFromMCP(params.arguments ?? [:])
        let result = await executor.execute(name: params.name, args: args, source: "mcp")
        return result.toMCPResult()
    }}
