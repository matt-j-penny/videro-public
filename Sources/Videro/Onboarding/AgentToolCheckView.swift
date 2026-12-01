import SwiftUI

/// For each subscription agent, the tool servers and built-in tools it reaches when Videro runs it.
struct AgentToolCheckView: View {
    let signedIn: Set<AgentProvider>
    let onConnect: () -> Void

    private enum CheckState: Sendable {
        case checking
        case finished(AgentToolReport)
        case notInstalled
        case failed
    }

    private struct CheckRequest: Equatable {
        let signedIn: Set<AgentProvider>
        let isViderosServerRunning: Bool
        let attempt: Int
    }

    private static let agents: [AgentProvider] = [.claudeCode, .codex]

    private let appState = AppState.shared
    @State private var states: [AgentProvider: CheckState] = [:]
    @State private var attempt = 0

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxl) {
            ForEach(Self.agents, id: \.self) { agent in
                SettingsSection(title: agent.displayName) {
                    agentContent(agent)
                }
            }
            Button(L10n.string("Check Again")) { attempt += 1 }
                .buttonStyle(.capsule(.secondary, size: .regular))
        }
        .task(id: CheckRequest(signedIn: signedIn, isViderosServerRunning: isViderosServerRunning, attempt: attempt)) {
            await runChecks()
        }
    }

    private var isViderosServerRunning: Bool { appState.mcpService?.isRunning ?? false }

    private func runChecks() async {
        let agents = Self.agents.filter(signedIn.contains)
        states = Dictionary(uniqueKeysWithValues: agents.map { ($0, .checking) })
        let videro = AgentToolCheck.viderosServer(
            isRunning: isViderosServerRunning,
            tools: ToolDefinitions.mcpServer.map(\.name.rawValue)
        )
        await withTaskGroup(of: (AgentProvider, CheckState).self) { group in
            for agent in agents {
                group.addTask {
                    do {
                        let report = agent == .codex
                            ? try await AgentToolCheck.codex(videro: videro)
                            : try await AgentToolCheck.claudeCode()
                        return (agent, .finished(report))
                    } catch AgentToolCheckError.agentNotInstalled {
                        return (agent, .notInstalled)
                    } catch {
                        Log.mcp.error("agent tool check failed agent=\(agent.rawValue) error=\(Log.detail(error))")
                        return (agent, .failed)
                    }
                }
            }
            for await (agent, state) in group where !Task.isCancelled {
                states[agent] = state
            }
        }
    }

    @ViewBuilder
    private func agentContent(_ agent: AgentProvider) -> some View {
        if !signedIn.contains(agent) {
            HStack(spacing: AppTheme.Spacing.sm) {
                statusRow(name: L10n.string("Not connected"), detail: nil, color: AppTheme.Text.mutedColor)
                Spacer()
                Button(L10n.string("Connect…"), action: onConnect)
                    .buttonStyle(.capsule(.secondary))
            }
        } else {
            switch states[agent] ?? .checking {
            case .checking:
                HStack(spacing: AppTheme.Spacing.sm) {
                    ProgressView().controlSize(.small)
                    Text(L10n.string("Checking…"))
                        .font(.system(size: AppTheme.FontSize.sm))
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                }
            case .notInstalled:
                statusRow(name: L10n.string("Not connected"), detail: L10n.string("Not installed on this Mac."), color: AppTheme.Text.mutedColor)
            case .failed:
                statusRow(name: L10n.string("Couldn't list the tools"), detail: nil, color: AppTheme.Status.errorColor)
            case .finished(let report):
                reportContent(report, agent: agent)
            }
        }
    }

    @ViewBuilder
    private func reportContent(_ report: AgentToolReport, agent: AgentProvider) -> some View {
        ForEach(report.servers) { server in
            serverRow(server)
        }
        if !report.builtInTools.isEmpty {
            statusRow(
                name: L10n.string("Built-in tools"),
                detail: report.builtInTools.joined(separator: ", "),
                color: AppTheme.Status.successColor
            )
        }
        if !report.includesUserServers {
            note(L10n.string("Videro runs \(agent.displayName) with only these tools. Tool servers you added to it yourself aren't loaded here."))
        } else if report.servers.contains(where: { $0.status == .configured }) {
            note(L10n.string("\(agent.displayName) starts the servers you added with each chat, so Videro can't check them ahead of time."))
        }
    }

    private func serverRow(_ server: AgentToolServer) -> some View {
        let (status, color): (String, Color) = switch server.status {
        case .connected: (L10n.string("Connected"), AppTheme.Status.successColor)
        case .configured: (L10n.string("Added"), AppTheme.Text.secondaryColor)
        case .connecting: (L10n.string("Connecting…"), AppTheme.Text.secondaryColor)
        case .needsSignIn: (L10n.string("Needs sign-in"), AppTheme.Status.errorColor)
        case .disabled: (L10n.string("Turned off"), AppTheme.Text.mutedColor)
        case .notConnected: (L10n.string("Not connected"), AppTheme.Status.errorColor)
        }
        var details = [status]
        if !server.tools.isEmpty { details.append(L10n.string("\(server.tools.count) tools")) }
        if case .notConnected(let detail) = server.status {
            if server.isVidero {
                details.append(L10n.string("Turn on the MCP server in Settings, Agent."))
            } else if let detail {
                details.append(detail)
            }
        }
        return statusRow(
            name: server.isVidero ? AppIdentity.name : server.name,
            detail: details.joined(separator: " · "),
            color: color
        )
    }

    private func statusRow(name: String, detail: String?, color: Color) -> some View {
        HStack(alignment: .top, spacing: AppTheme.Spacing.sm) {
            Circle()
                .fill(color)
                .frame(width: AppTheme.Spacing.smMd, height: AppTheme.Spacing.smMd)
                .padding(.top, AppTheme.Spacing.xs)
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                Text(verbatim: name)
                    .font(.system(size: AppTheme.FontSize.md, weight: AppTheme.FontWeight.medium))
                    .foregroundStyle(AppTheme.Text.primaryColor)
                if let detail {
                    Text(verbatim: detail)
                        .font(.system(size: AppTheme.FontSize.sm))
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: AppTheme.FontSize.sm))
            .foregroundStyle(AppTheme.Text.tertiaryColor)
            .fixedSize(horizontal: false, vertical: true)
    }
}
