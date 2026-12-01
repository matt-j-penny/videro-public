import AppKit
import SwiftUI

enum OnboardingCompletion {
    static let defaultsKey = "onboarding.completed"

    static func isCompleted(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: defaultsKey)
    }

    static func markCompleted(in defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: defaultsKey)
    }

    /// Anyone who made a project before onboarding existed has a project registry, and skips onboarding.
    @concurrent
    static func isExistingInstall(
        registryURL: URL = Project.storageDirectory.appendingPathComponent(Project.registryFilename)
    ) async -> Bool {
        FileManager.default.fileExists(atPath: registryURL.path)
    }
}

enum OnboardingStep: Int, CaseIterable, Identifiable {
    case agent
    case tools
    case deepgram
    case transcriptionModel
    case soundEffects

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .agent: L10n.key("AI Agent")
        case .tools: L10n.key("Agent Tools")
        case .deepgram: L10n.key("Deepgram")
        case .transcriptionModel: L10n.key("On-Device Model")
        case .soundEffects: L10n.key("Sound Effects")
        }
    }

    var summary: String {
        switch self {
        case .agent: L10n.key("Connect Claude or ChatGPT to edit with Videro's agent on your subscription.")
        case .tools: L10n.key("What your agent can reach when it edits in Videro.")
        case .deepgram: L10n.key("Add a Deepgram key for accurate transcripts, rough cuts and captions.")
        case .transcriptionModel: L10n.key("Download the speech model to dictate markers on this Mac.")
        case .soundEffects: L10n.key("A library of sound effects for you and the agent to place in your edits.")
        }
    }

    var systemImage: String {
        switch self {
        case .agent: "paperplane"
        case .tools: "wrench.and.screwdriver"
        case .deepgram: "text.quote"
        case .transcriptionModel: "waveform"
        case .soundEffects: "speaker.wave.2"
        }
    }
}

struct OnboardingView: View {
    let onFinish: () -> Void

    @State private var step: OnboardingStep = .agent
    @State private var signedInSubscriptions: Set<AgentProvider> = []

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: AppTheme.Settings.sidebarWidth)
            VStack(alignment: .leading, spacing: 0) {
                header
                ScrollView {
                    content
                        .frame(maxWidth: AppTheme.Settings.contentMaxWidth, alignment: .leading)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, AppTheme.Spacing.xxl)
                        .padding(.bottom, AppTheme.Spacing.xxl)
                }
                .scrollEdgeEffectStyle(.soft, for: .top)
                footer
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(AppTheme.Background.baseColor.opacity(AppTheme.Opacity.medium))
        }
        .frame(minWidth: AppTheme.Window.settingsMin.width, minHeight: AppTheme.Window.settingsMin.height)
        .background(.ultraThinMaterial)
        .focusEffectDisabled()
        .task { signedInSubscriptions = await AgentCredentialSnapshot.loadSignedInSubscriptions() }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            ForEach(OnboardingStep.allCases) { item in
                SidebarRowButton(
                    label: item.label,
                    systemImage: item.systemImage,
                    isSelected: step == item,
                    action: { step = item }
                )
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, AppTheme.Spacing.smMd)
        .padding(.vertical, AppTheme.Spacing.md)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            Text(L10n.string(key: step.label))
                .font(.system(size: AppTheme.FontSize.title1, weight: AppTheme.FontWeight.regular))
                .foregroundStyle(AppTheme.Text.primaryColor)
            Text(L10n.string(key: step.summary))
                .font(.system(size: AppTheme.FontSize.md))
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: AppTheme.Settings.contentMaxWidth, alignment: .leading)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, AppTheme.Spacing.xxl)
        .padding(.vertical, AppTheme.Spacing.xxl)
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case .agent:
            SettingsSection(title: L10n.string("Subscriptions")) {
                AgentSubscriptionRows(signedIn: $signedInSubscriptions)
            }
        case .tools:
            AgentToolCheckView(signedIn: signedInSubscriptions) { step = .agent }
        case .deepgram:
            SettingsSection(title: L10n.string("Cloud Transcription")) {
                DeepgramKeySection()
            }
        case .transcriptionModel:
            SettingsSection(title: L10n.string("Models")) {
                ParakeetModelRow()
            }
        case .soundEffects:
            SettingsSection(title: L10n.string("Sound Effects")) {
                soundEffectsPack
            }
        }
    }

    // ponytail: placeholder until the sound effects pack and library exist; no download or storage yet.
    private var soundEffectsPack: some View {
        HStack(alignment: .top, spacing: AppTheme.Spacing.md) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                Text(L10n.string("Sound Effects Pack"))
                    .font(.system(size: AppTheme.FontSize.md, weight: AppTheme.FontWeight.regular))
                    .foregroundStyle(AppTheme.Text.primaryColor)
                Text(L10n.string("About 6,000 sound effects in one 2 GB download."))
                    .font(.system(size: AppTheme.FontSize.sm))
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: AppTheme.Spacing.lg)
            Text(L10n.string("Coming Soon"))
                .font(.system(size: AppTheme.FontSize.xs, weight: AppTheme.FontWeight.medium))
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .padding(.horizontal, AppTheme.Spacing.smMd)
                .padding(.vertical, AppTheme.Spacing.xxs)
                .background(Capsule().fill(AppTheme.Background.raisedColor))
        }
    }

    private var footer: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Button(L10n.string("Set Up Later"), action: onFinish)
                .buttonStyle(.plain)
                .font(.system(size: AppTheme.FontSize.sm))
                .foregroundStyle(AppTheme.Text.secondaryColor)
            Spacer()
            if let previous = OnboardingStep(rawValue: step.rawValue - 1) {
                Button(L10n.string("Back")) { step = previous }
                    .buttonStyle(.capsule(.secondary, size: .regular))
            }
            if let next = OnboardingStep(rawValue: step.rawValue + 1) {
                Button(L10n.string("Continue")) { step = next }
                    .buttonStyle(.capsule(.prominent, size: .regular))
            } else {
                Button(L10n.string("Done"), action: onFinish)
                    .buttonStyle(.capsule(.prominent, size: .regular))
            }
        }
        .padding(.horizontal, AppTheme.Spacing.xxl)
        .padding(.vertical, AppTheme.Spacing.lg)
    }
}

/// Shown once on first launch; Help, Set Up Videro reopens it. Closing it in any way counts as done.
@MainActor
final class OnboardingWindowController: NSWindowController, NSWindowDelegate {
    static let shared = OnboardingWindowController()

    private init() {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: AppTheme.Window.settingsMin),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        window.title = L10n.string("Set Up Videro")
        window.backgroundColor = AppTheme.Background.base.withAlphaComponent(0.4)
        window.isOpaque = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func showIfNeeded() async {
        guard !OnboardingCompletion.isCompleted() else { return }
        if await OnboardingCompletion.isExistingInstall() {
            OnboardingCompletion.markCompleted()
            return
        }
        show()
    }

    func show() {
        guard let window else { return }
        if !window.isVisible {
            let view = OnboardingView { [weak self] in self?.close() }
                .appLocalization()
                .tint(AppTheme.Accent.primary)
            window.contentViewController = NSHostingController(rootView: view)
            window.setContentSize(AppTheme.Window.settingsMin)
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        OnboardingCompletion.markCompleted()
        // Drops the view so its checks and tasks stop with the window.
        window?.contentViewController = nil
    }
}
