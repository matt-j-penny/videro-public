import AppKit
import SwiftUI

/// Connects a subscription in place: installs its tool if needed, then signs in through the browser.
struct SubscriptionConnectView: View {
    let provider: AgentProvider
    var variant: CapsuleButtonStyle.Variant = .prominent
    var onConnected: () -> Void = {}

    private let connector = AgentSubscriptionConnector.shared

    var body: some View {
        let presentation = provider.connectPresentation
        VStack(spacing: AppTheme.Spacing.sm) {
            switch connector.state {
            case .installing(provider):
                progress(presentation.installing)
            case .signingIn(provider):
                progress(L10n.string("Finish signing in in your browser."))
            default:
                Button(action: connect) {
                    Label(presentation.connect, systemImage: "link")
                        .font(.system(size: AppTheme.FontSize.mdLg, weight: AppTheme.FontWeight.semibold))
                }
                .buttonStyle(.capsule(variant, size: .regular))
                .disabled(connector.isBusy)
            }
            switch connector.state {
            case .failed(provider, .install):
                failure(presentation.installFailed)
                Button(presentation.get) { NSWorkspace.shared.open(presentation.getURL) }
                    .buttonStyle(.capsule(.secondary))
            case .failed(provider, .signIn):
                failure(L10n.string("Sign-in didn't finish. Try again."))
            default:
                EmptyView()
            }
        }
    }

    private func progress(_ message: String) -> some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            ProgressView()
                .controlSize(.small)
            Text(verbatim: message)
                .font(.system(size: AppTheme.FontSize.sm))
                .foregroundStyle(AppTheme.Text.secondaryColor)
            Button(L10n.string("Cancel")) { connector.cancel() }
                .buttonStyle(.capsule(.secondary))
        }
    }

    private func failure(_ message: String) -> some View {
        Text(verbatim: message)
            .font(.system(size: AppTheme.FontSize.sm))
            .foregroundStyle(AppTheme.Status.errorColor)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func connect() {
        Task {
            if await connector.connect(provider) { onConnected() }
        }
    }
}

/// The connect flow as a sheet, for a subscription model picked before its sign-in exists.
struct SubscriptionConnectSheet: View {
    let provider: AgentProvider
    let onConnected: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let presentation = provider.connectSheetPresentation
        VStack(spacing: AppTheme.Spacing.lg) {
            Text(verbatim: presentation.title)
                .font(.system(size: AppTheme.FontSize.lg, weight: AppTheme.FontWeight.semibold))
                .foregroundStyle(AppTheme.Text.primaryColor)
            Text(verbatim: presentation.detail)
                .font(.system(size: AppTheme.FontSize.sm))
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            SubscriptionConnectView(provider: provider) {
                onConnected()
                dismiss()
            }
            Button(L10n.string("Not Now")) {
                AgentSubscriptionConnector.shared.cancel()
                dismiss()
            }
            .buttonStyle(.capsule(.secondary))
            .keyboardShortcut(.cancelAction)
        }
        .padding(AppTheme.Spacing.xxl)
        .frame(width: AppTheme.Agent.connectSheetWidth)
        .appSheetBackground()
    }
}

@MainActor
private extension AgentProvider {
    var connectSheetPresentation: (title: String, detail: String) {
        switch self {
        case .codex:
            (
                L10n.string("Connect Your ChatGPT Subscription"),
                L10n.string("These models run through Codex on your ChatGPT subscription, with no API key. Connecting signs in through your browser.")
            )
        case .claudeCode, .anthropic, .openAI:
            (
                L10n.string("Connect Your Claude Subscription"),
                L10n.string("These models run through Claude Code on your Claude subscription, with no API key. Connecting installs Claude Code if needed and signs in through your browser.")
            )
        }
    }

    var connectPresentation: (connect: String, installing: String, installFailed: String, get: String, getURL: URL) {
        switch self {
        case .codex:
            (
                L10n.string("Connect ChatGPT subscription"),
                L10n.string("Installing Codex…"),
                L10n.string("Codex isn't installed. Install the ChatGPT app, then connect again."),
                L10n.string("Get ChatGPT"),
                URL(string: "https://chatgpt.com/download")!
            )
        case .claudeCode, .anthropic, .openAI:
            (
                L10n.string("Connect Claude subscription"),
                L10n.string("Installing Claude Code…"),
                L10n.string("Couldn't install Claude Code. Install it yourself, then connect again."),
                L10n.string("Get Claude Code"),
                URL(string: "https://claude.com/claude-code")!
            )
        }
    }
}
