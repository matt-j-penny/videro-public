import Foundation
import VideroCore

/// A model the agent panel offers, from VideroCore's catalog.
public struct AgentModelInfo: Encodable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var provider: String
    /// Reasoning efforts the model takes, in menu order.
    public var efforts: [String]
    /// Claude Code models: the `--model` alias.
    public var claudeCodeAlias: String?

    static let all: [AgentModelInfo] = AgentModel.allCases.map { model in
        AgentModelInfo(
            id: model.rawValue,
            name: model.displayName { ClaudeCode.knownModelIDs[$0] ?? $0 },
            provider: model.provider.rawValue,
            efforts: model.supportedReasoningEfforts.map(\.rawValue),
            claudeCodeAlias: model.provider == .claudeCode ? model.claudeCodeModelAlias : nil
        )
    }
}
