import SwiftUI

struct TranscriptionPane: View {
    private let store = ParakeetModelStore.shared
    @AppStorage(VoiceMarkerSettings.Key.microphoneID) private var microphoneID = ""
    @AppStorage(VoiceMarkerSettings.Key.holdDelaySeconds) private var holdDelay = VoiceMarkerSettings.defaultHoldDelaySeconds
    @AppStorage(VoiceMarkerSettings.Key.resumesPlayback) private var resumesPlayback = VoiceMarkerSettings.defaultResumesPlayback
    @AppStorage(VoiceMarkerSettings.Key.keepsEditorOpen) private var keepsEditorOpen = VoiceMarkerSettings.defaultKeepsEditorOpen
    @AppStorage(VoiceMarkerSettings.Key.colorHex) private var colorHex = VoiceMarkerSettings.defaultColorHex
    @State private var microphones: [RecordingDevice] = []

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxl) {
            SettingsSection(title: L10n.string("Models")) {
                parakeetRow
            }
            SettingsSection(title: L10n.string("Voice Markers")) {
                voiceMarkerSettings
            }
        }
        .task { await store.refresh() }
        .task { microphones = await RecordingDevice.microphones() }
    }

    @ViewBuilder
    private var voiceMarkerSettings: some View {
        settingRow(
            title: L10n.string("Microphone"),
            subtitle: L10n.string("Uses the system default when the chosen microphone is not connected.")
        ) {
            Picker(String(), selection: $microphoneID) {
                Text(L10n.string("System Default")).tag("")
                ForEach(microphones) { device in
                    Text(verbatim: device.name).tag(device.id)
                }
                if !microphoneID.isEmpty, !microphones.contains(where: { $0.id == microphoneID }) {
                    Text(L10n.string("Not Connected")).tag(microphoneID)
                }
            }
            .labelsHidden()
            .fixedSize()
            .accessibilityLabel(L10n.string("Microphone"))
        }
        settingRow(
            title: L10n.string("Hold delay"),
            subtitle: L10n.string("How long to hold M before recording starts. A shorter tap adds a marker without recording.")
        ) {
            Picker(String(), selection: $holdDelay) {
                ForEach(VoiceMarkerSettings.holdDelayOptions, id: \.self) { seconds in
                    Text(verbatim: "\(seconds.formatted(.number.precision(.fractionLength(1)))) s").tag(seconds)
                }
            }
            .labelsHidden()
            .fixedSize()
            .accessibilityLabel(L10n.string("Hold delay"))
        }
        settingRow(
            title: L10n.string("Marker color"),
            subtitle: L10n.string("Applied to markers when a dictation finishes.")
        ) {
            EmptyView()
        }
        MarkerColorPicker(selection: TextStyle.RGBA(hex: colorHex) ?? VoiceMarkerSettings.color) {
            colorHex = $0.hexString
        }
        SettingsToggleRow(
            title: L10n.string("Resume playback"),
            subtitle: L10n.string("Continue playing after dictation if the video was playing when you pressed M."),
            isOn: $resumesPlayback
        )
        SettingsToggleRow(
            title: L10n.string("Keep marker editor open"),
            subtitle: L10n.string("Leave the marker editor open after dictation so you can review the comment."),
            isOn: $keepsEditorOpen
        )
    }

    private func settingRow<Control: View>(
        title: String,
        subtitle: String,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(alignment: .center, spacing: AppTheme.Spacing.md) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                Text(verbatim: title)
                    .font(.system(size: AppTheme.FontSize.md, weight: AppTheme.FontWeight.regular))
                    .foregroundStyle(AppTheme.Text.primaryColor)
                Text(verbatim: subtitle)
                    .font(.system(size: AppTheme.FontSize.sm))
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: AppTheme.Spacing.lg)
            control()
        }
        .frame(maxWidth: .infinity)
    }

    private var parakeetRow: some View {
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
