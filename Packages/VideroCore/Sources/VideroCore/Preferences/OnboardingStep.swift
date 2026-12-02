import Foundation

/// The first-launch setup steps, in order. Closing setup in any way counts as done.
public enum OnboardingStep: Int, CaseIterable, Identifiable, Sendable {
    case agent
    case tools
    case deepgram
    case transcriptionModel
    case soundEffects

    /// Where finishing setup is remembered.
    public static let completedKey = "onboarding.completed"

    public var id: Int { rawValue }

    public var label: String {
        switch self {
        case .agent: L10n.key("AI Agent")
        case .tools: L10n.key("Agent Tools")
        case .deepgram: L10n.key("Deepgram")
        case .transcriptionModel: L10n.key("On-Device Model")
        case .soundEffects: L10n.key("Sound Effects")
        }
    }

    public var summary: String {
        switch self {
        case .agent: L10n.key("Connect Claude or ChatGPT to edit with Videro's agent on your subscription.")
        case .tools: L10n.key("What your agent can reach when it edits in Videro.")
        case .deepgram: L10n.key("Add a Deepgram key for accurate transcripts, rough cuts and captions.")
        case .transcriptionModel:
            #if os(macOS)
            L10n.key("Download the speech model to dictate markers on this Mac.")
            #else
            L10n.key("Download the speech model to dictate markers on this PC.")
            #endif
        case .soundEffects: L10n.key("A library of sound effects for you and the agent to place in your edits.")
        }
    }
}
