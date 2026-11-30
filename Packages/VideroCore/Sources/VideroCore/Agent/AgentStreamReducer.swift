import Foundation

/// Folds stream events into the assistant message's content blocks.
public struct AgentStreamReducer: Sendable {
    public private(set) var blocks: [AgentContentBlock] = []
    public private(set) var stopReason: AgentStopReason = .endTurn
    private let model: AgentModel

    public init(model: AgentModel) {
        self.model = model
    }

    @discardableResult
    public mutating func apply(_ event: AgentStreamEvent) -> Bool {
        switch event {
        case .thinkingDelta(let chunk):
            updateThinking(textDelta: chunk)
        case .thinkingSignature(let signature):
            updateThinking(signatureDelta: signature)
        case .redactedThinking(let data):
            blocks.append(.redactedThinking(data: data))
        case .reasoningSummaryDelta(let chunk):
            let existing = takeStreamingReasoningSummary()
            blocks.append(.openAIReasoning(
                summary: existing + chunk,
                encryptedContent: "",
                itemID: nil,
                model: model.rawValue
            ))
        case .reasoningComplete(let itemID, let summary, let encryptedContent):
            let existing = takeStreamingReasoningSummary()
            blocks.append(.openAIReasoning(
                summary: summary.isEmpty ? existing : summary,
                encryptedContent: encryptedContent,
                itemID: itemID,
                model: model.rawValue
            ))
        case .textDelta(let chunk):
            if case .text(let existing)? = blocks.last {
                blocks[blocks.count - 1] = .text(existing + chunk)
            } else {
                blocks.append(.text(chunk))
            }
        case .toolUseComplete(let id, let name, let inputJSON):
            blocks.append(.toolUse(id: id, name: name, inputJSON: inputJSON))
        case .messageStop(let reason):
            stopReason = reason
            return false
        }
        return true
    }

    private mutating func updateThinking(
        textDelta: String = "",
        signatureDelta: String = ""
    ) {
        if case .thinking(let text, let signature)? = blocks.last {
            blocks[blocks.count - 1] = .thinking(
                text: text + textDelta,
                signature: signature + signatureDelta
            )
        } else {
            blocks.append(.thinking(text: textDelta, signature: signatureDelta))
        }
    }

    private mutating func takeStreamingReasoningSummary() -> String {
        guard case .openAIReasoning(let summary, _, _, let existingModel)? = blocks.last,
              existingModel == model.rawValue else { return "" }
        blocks.removeLast()
        return summary
    }
}
