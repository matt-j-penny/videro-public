import SwiftUI

/// The Claude and ChatGPT subscription sign-ins, each with a connect button while signed out.
struct AgentSubscriptionRows: View {
    @Binding var signedIn: Set<AgentProvider>

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            row(
                provider: .claudeCode,
                title: L10n.string("Claude Subscription"),
                ready: L10n.string("Connected. Pick a Claude Code model in the chat to use your subscription, with no API key."),
                missing: L10n.string("Chat on your Claude subscription, with no API key. Connecting installs Claude Code if needed and signs in through your browser.")
            )
            row(
                provider: .codex,
                title: L10n.string("ChatGPT Subscription"),
                ready: L10n.string("Connected. Pick a Codex model in the chat to use your ChatGPT subscription, with no API key."),
                missing: L10n.string("Chat on your ChatGPT subscription, with no API key. Connecting signs in to Codex through your browser.")
            )
        }
    }

    private func row(provider: AgentProvider, title: String, ready: String, missing: String) -> some View {
        let connected = signedIn.contains(provider)
        return VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            Text(verbatim: title)
                .font(.system(size: AppTheme.FontSize.md, weight: AppTheme.FontWeight.medium))
                .foregroundStyle(AppTheme.Text.primaryColor)
            HStack(spacing: AppTheme.Spacing.sm) {
                Circle()
                    .fill(connected ? AppTheme.Status.successColor : AppTheme.Text.mutedColor)
                    .frame(width: AppTheme.Spacing.smMd, height: AppTheme.Spacing.smMd)
                Text(verbatim: connected ? ready : missing)
                    .font(.system(size: AppTheme.FontSize.sm))
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !connected {
                SubscriptionConnectView(provider: provider, variant: .secondary) {
                    signedIn.insert(provider)
                }
                .padding(.top, AppTheme.Spacing.xs)
            }
        }
    }
}
