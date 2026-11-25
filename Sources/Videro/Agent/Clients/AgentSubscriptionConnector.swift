import Foundation
import Observation

/// Installs and signs in a subscription tool. One at a time: the sign-in belongs to the Mac, not a project.
@Observable
@MainActor
final class AgentSubscriptionConnector {
    static let shared = AgentSubscriptionConnector()

    enum Failure: Equatable, Sendable { case install, signIn }

    enum State: Equatable, Sendable {
        case idle
        case installing(AgentProvider)
        case signingIn(AgentProvider)
        case failed(AgentProvider, Failure)
    }

    private(set) var state: State = .idle
    private var task: Task<Bool, Never>?

    var isBusy: Bool { task != nil }

    func connect(_ provider: AgentProvider) async -> Bool {
        guard task == nil else { return false }
        let task = Task { await run(provider) }
        self.task = task
        let connected = await task.value
        self.task = nil
        if connected {
            state = .idle
            NotificationCenter.default.post(name: .agentAPIKeyChanged, object: provider.rawValue)
        } else if task.isCancelled {
            state = .idle
        }
        return connected
    }

    func cancel() {
        task?.cancel()
    }

    private func run(_ provider: AgentProvider) async -> Bool {
        var cli = await Self.cli(for: provider)
        if cli?.executable == nil {
            guard let installCommand = cli?.installCommand else {
                state = .failed(provider, .install)
                return false
            }
            state = .installing(provider)
            let status = await AgentCLISignIn.exitStatus(URL(fileURLWithPath: "/bin/bash"), arguments: ["-c", installCommand])
            cli = await Self.cli(for: provider)
            guard status == 0, cli?.executable != nil else {
                state = .failed(provider, .install)
                return false
            }
        }
        guard let cli, !Task.isCancelled else { return false }
        state = .signingIn(provider)
        _ = await AgentCLISignIn.exitStatus(cli.executable, arguments: cli.loginArguments)
        // The login command's exit code isn't proof; the tool's own status is.
        guard !Task.isCancelled, await AgentCLISignIn.isSignedIn(provider) else {
            state = .failed(provider, .signIn)
            return false
        }
        return true
    }

    @concurrent
    private static func cli(for provider: AgentProvider) async -> AgentSubscriptionCLI? {
        provider.subscriptionCLI
    }
}
