import SwiftUI

/// The Deepgram key, with what connecting it changes.
struct DeepgramKeySection: View {
    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xl) {
            Text(L10n.string("Connect Deepgram for verbatim transcripts with accurate word timing, used for rough cuts, captions and search. Audio is uploaded to Deepgram. Without a key, or when Deepgram can't be reached, Videro transcribes on-device. Stored in the macOS Keychain."))
                .font(.system(size: AppTheme.FontSize.sm))
                .foregroundStyle(AppTheme.Text.tertiaryColor)
                .fixedSize(horizontal: false, vertical: true)
            APIKeySettingRow(
                title: L10n.string("Deepgram API Key"),
                getKeyTitle: L10n.string("Get Deepgram API key"),
                placeholder: L10n.string("Paste a Deepgram API key"),
                consoleURL: URL(string: "https://console.deepgram.com")!,
                load: { await DeepgramConnection.apiKey() ?? "" },
                save: { key in
                    if let key {
                        try await DeepgramConnection.connect(key)
                    } else {
                        await DeepgramConnection.disconnect()
                    }
                }
            )
        }
    }
}

/// The on-device Parakeet model: install state, download progress, and the action for that state.
struct ParakeetModelRow: View {
    private let store = ParakeetModelStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            HStack(alignment: .top, spacing: AppTheme.Spacing.md) {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    Text(verbatim: ParakeetModelStore.displayName)
                        .font(.system(size: AppTheme.FontSize.md, weight: AppTheme.FontWeight.regular))
                        .foregroundStyle(AppTheme.Text.primaryColor)
                    Text(L10n.string("On-device speech recognition for voice markers. Hold M while watching to dictate a marker."))
                        .font(.system(size: AppTheme.FontSize.sm))
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                        .fixedSize(horizontal: false, vertical: true)
                    statusText
                        .font(.system(size: AppTheme.FontSize.xs).monospacedDigit())
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                        .padding(.top, AppTheme.Spacing.xs)
                }
                Spacer(minLength: AppTheme.Spacing.lg)
                actionButton
            }
            if case .downloading(let fraction) = store.state {
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
                    .controlSize(.small)
            }
        }
        .task { await store.refresh() }
    }

    @ViewBuilder
    private var statusText: some View {
        switch store.state {
        case .unknown:
            Text(verbatim: " ")
        case .unavailable:
            Text(L10n.string("Not available in this build."))
        case .notInstalled:
            Text(L10n.string("\(Self.downloadSize) download"))
        case .downloading(let fraction):
            Text(L10n.string("Downloading… \(fraction.formatted(.percent.precision(.fractionLength(0))))"))
        case .removing:
            Text(L10n.string("Removing…"))
        case .installed:
            Text(L10n.string("Downloaded"))
        case .failed(let message):
            Text(verbatim: message)
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        switch store.state {
        case .notInstalled:
            Button(L10n.string("Download")) { store.download() }
                .buttonStyle(actionButtonStyle)
        case .failed:
            Button(L10n.string("Try Again")) { store.download() }
                .buttonStyle(actionButtonStyle)
        case .downloading:
            Button(L10n.string("Cancel")) { store.cancelDownload() }
                .buttonStyle(actionButtonStyle)
        case .installed:
            Button(L10n.string("Remove")) { Task { await store.remove() } }
                .buttonStyle(actionButtonStyle)
        case .unknown, .unavailable, .removing:
            EmptyView()
        }
    }

    private static let downloadSize = ByteCountFormatter.string(
        fromByteCount: ParakeetModelStore.downloadBytes, countStyle: .file
    )

    private var actionButtonStyle: CapsuleButtonStyle {
        .init(
            variant: .secondary,
            size: .small,
            fill: AnyShapeStyle(AppTheme.Background.raisedColor)
        )
    }
}
