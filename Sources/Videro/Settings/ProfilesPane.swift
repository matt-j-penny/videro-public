import AVFoundation
import AppKit
import SwiftUI

/// Editing profiles: how you like your videos cut.
struct ProfilesPane: View {
    @Bindable private var store = EditingProfileStore.shared
    private let templateCatalog = MotionTemplateCatalog.shared
    @State private var selectedID: String?
    @State private var errorMessage: String?
    @State private var pendingDeletion: EditingProfile?
    @State private var templatePickerList: EditingProfileStore.TemplateList?
    @State private var soundEffectPlayer = AVPlayer()

    private var selected: EditingProfile? {
        store.profiles.first { $0.id == selectedID } ?? store.activeProfile ?? store.profiles.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxl) {
            Text(L10n.string("A profile describes how you like your videos edited. The AI agent follows the active profile, or any profile you name, when it edits for you."))
                .font(.system(size: AppTheme.FontSize.sm))
                .foregroundStyle(AppTheme.Text.tertiaryColor)
                .fixedSize(horizontal: false, vertical: true)

            toolbar

            if let errorMessage {
                Text(verbatim: errorMessage)
                    .font(.system(size: AppTheme.FontSize.sm))
                    .foregroundStyle(AppTheme.Status.errorColor)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let profile = selected {
                editor(for: profile)
                    .id(profile.id)
            } else {
                Text(L10n.string("No profiles yet. Create one to get started."))
                    .font(.system(size: AppTheme.FontSize.md))
                    .foregroundStyle(AppTheme.Text.secondaryColor)
            }
        }
        .task { await templateCatalog.loadForDisplay() }
        .onDisappear { soundEffectPlayer.pause() }
        .confirmationDialog(
            L10n.string("Delete this profile?"),
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } })
        ) {
            Button(L10n.string("Delete"), role: .destructive) {
                if let profile = pendingDeletion { attempt { try store.delete(profile.id) } }
                selectedID = nil
            }
        } message: {
            Text(verbatim: pendingDeletion?.name ?? "")
        }
    }

    private var toolbar: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            if !store.profiles.isEmpty {
                Menu {
                    ForEach(store.profiles) { profile in
                        Button {
                            selectedID = profile.id
                        } label: {
                            Text(verbatim: profile.id == store.activeProfileID ? "\(profile.name) (\(L10n.string("Active")))" : profile.name)
                        }
                    }
                } label: {
                    Text(verbatim: selected?.name ?? "")
                }
                .menuStyle(.button)
                .fixedSize()
                .accessibilityLabel(L10n.string("Profile"))
            }
            Button(L10n.string("New")) {
                attempt { selectedID = try store.add(EditingProfile(name: L10n.string("New Profile"))).id }
            }
            if let profile = selected {
                Button(L10n.string("Duplicate")) {
                    attempt { selectedID = try store.duplicate(profile.id)?.id }
                }
                Button(L10n.string("Delete"), role: .destructive) { pendingDeletion = profile }
            }
            Spacer(minLength: 0)
        }
        .buttonStyle(.capsule(.secondary))
    }

    @ViewBuilder
    private func editor(for profile: EditingProfile) -> some View {
        SettingsSection(title: L10n.string("Profile")) {
            ProfileFieldRow(label: L10n.string("Name")) {
                CommittedTextField(text: profile.name) { new in
                    attempt { try store.update(profile.id) { $0.name = new } }
                }
            }
            SettingsToggleRow(
                title: L10n.string("Active"),
                subtitle: L10n.string("The AI agent follows this profile unless you name another one."),
                isOn: Binding(
                    get: { store.activeProfileID == profile.id },
                    set: { if $0 { store.activeProfileID = profile.id } }
                )
            )
        }
        SettingsSection(title: L10n.string("Rules")) {
            Text(L10n.string("Rules the AI agent always follows when it edits with this profile."))
                .font(.system(size: AppTheme.FontSize.sm))
                .foregroundStyle(AppTheme.Text.tertiaryColor)
            StringListEditor(items: profile.rules, placeholder: L10n.string("Add a rule and press Return")) { new in
                attempt { try store.update(profile.id) { $0.rules = new } }
            }
        }
        SettingsSection(title: L10n.string("Brand")) {
            colorRow(L10n.string("Primary color"), \.primaryColor, profile)
            colorRow(L10n.string("Accent color"), \.accentColor, profile)
            colorRow(L10n.string("Text color"), \.textColor, profile)
            colorRow(L10n.string("Background color"), \.backgroundColor, profile)
            fontRow(L10n.string("Heading font"), \.headingFont, profile)
            fontRow(L10n.string("Caption and body font"), \.bodyFont, profile)
        }
        SettingsSection(title: L10n.string("Cutting")) {
            ProfileValueRow(label: L10n.string("Quiet kept before speech")) {
                Stepper(
                    L10n.string("\(profile.cutting.handles.before) frames"),
                    value: Binding(
                        get: { profile.cutting.handles.before },
                        set: { new in attempt { try store.update(profile.id) { $0.cutting.handles.before = new } } }
                    ),
                    in: CutHandles.range
                )
            }
            ProfileValueRow(label: L10n.string("Quiet kept after speech")) {
                Stepper(
                    L10n.string("\(profile.cutting.handles.after) frames"),
                    value: Binding(
                        get: { profile.cutting.handles.after },
                        set: { new in attempt { try store.update(profile.id) { $0.cutting.handles.after = new } } }
                    ),
                    in: CutHandles.range
                )
            }
            ProfileValueRow(label: L10n.string("Minimum pause to cut")) {
                Stepper(
                    L10n.string("\(profile.cutting.minimumPauseSeconds.formatted(.number.precision(.fractionLength(2)))) seconds"),
                    value: Binding(
                        get: { profile.cutting.minimumPauseSeconds },
                        set: { new in attempt { try store.update(profile.id) { $0.cutting.minimumPauseSeconds = (new * 100).rounded() / 100 } } }
                    ),
                    in: SilenceRemovalSettings.minimumPauseRange,
                    step: 0.05
                )
            }
            ProfileFieldRow(label: L10n.string("Filler words")) {
                StringListEditor(items: profile.cutting.fillerWords, placeholder: L10n.string("Add a filler word and press Return")) { new in
                    attempt { try store.update(profile.id) { $0.cutting.fillerWords = new } }
                }
            }
        }
        SettingsSection(title: L10n.string("Templates")) {
            Text(L10n.string("Motion templates the AI agent should use, and when. It follows these in edits and storyboards."))
                .font(.system(size: AppTheme.FontSize.sm))
                .foregroundStyle(AppTheme.Text.tertiaryColor)
            templateList(\.templates, profile)
        }
        SettingsSection(title: L10n.string("Sound Effects")) {
            Text(L10n.string("Sound effects the AI agent should use, and when. Add WAV, AIFF, MP3, M4A or any other audio file."))
                .font(.system(size: AppTheme.FontSize.sm))
                .foregroundStyle(AppTheme.Text.tertiaryColor)
            ForEach(profile.soundEffects) { effect in
                soundEffectRow(effect, profile)
            }
            Button(L10n.string("Add Sound Effects…")) { addSoundEffects(to: profile) }
                .buttonStyle(.capsule(.secondary))
        }
        SettingsSection(title: L10n.string("Transitions")) {
            Text(L10n.string("How you like to move between shots and sections. The AI agent follows these notes and uses these templates for transitions."))
                .font(.system(size: AppTheme.FontSize.sm))
                .foregroundStyle(AppTheme.Text.tertiaryColor)
            CommittedTextField(
                text: profile.transitions.notes,
                placeholder: L10n.string("For example: hard cuts within a section, a whip pan into each new section"),
                lineLimit: 3...10
            ) { new in
                attempt { try store.update(profile.id) { $0.transitions.notes = new.trimmingCharacters(in: .whitespacesAndNewlines) } }
            }
            templateList(\.transitions.templates, profile)
        }
        notesSection(
            L10n.string("Captions"),
            description: L10n.string("How captions should look, read and sit on screen."),
            placeholder: L10n.string("For example: three or four words at a time, numbers as digits, captions hold under graphics"),
            \.captions, profile
        )
        notesSection(
            L10n.string("Motion Graphics"),
            description: L10n.string("How much motion graphics to use, how they animate and where they sit."),
            placeholder: L10n.string("For example: cut to the graphic, then animate it in; keep graphics off the face; show logos in colour"),
            \.motionGraphics, profile
        )
        notesSection(
            L10n.string("Music and Audio"),
            description: L10n.string("How music, levels and sound sit under the voice."),
            placeholder: L10n.string("For example: music under the voice at all times, duck it while speaking, swell it on section changes"),
            \.musicAndAudio, profile
        )
        notesSection(
            L10n.string("B-roll and Layouts"),
            description: L10n.string("When to cut away to B-roll, and which layouts and picture-in-picture positions to use."),
            placeholder: L10n.string("For example: B-roll every 10 to 15 seconds, speaker picture-in-picture in the bottom right over screen recordings"),
            \.brollAndLayouts, profile
        )
    }

    private func notesSection(
        _ title: String, description: String, placeholder: String,
        _ notes: WritableKeyPath<EditingProfile, String>, _ profile: EditingProfile
    ) -> some View {
        SettingsSection(title: title) {
            Text(description)
                .font(.system(size: AppTheme.FontSize.sm))
                .foregroundStyle(AppTheme.Text.tertiaryColor)
            CommittedTextField(text: profile[keyPath: notes], placeholder: placeholder, lineLimit: 3...10) { new in
                attempt { try store.update(profile.id) { $0[keyPath: notes] = new.trimmingCharacters(in: .whitespacesAndNewlines) } }
            }
        }
    }

    @ViewBuilder
    private func templateList(_ list: EditingProfileStore.TemplateList, _ profile: EditingProfile) -> some View {
        ForEach(profile[keyPath: list]) { note in
            templateRow(note, list, profile)
        }
        HStack(spacing: AppTheme.Spacing.sm) {
            Button(L10n.string("Add Template…")) { templatePickerList = list }
                .popover(
                    isPresented: Binding(get: { templatePickerList == list }, set: { if !$0 { templatePickerList = nil } }),
                    arrowEdge: .bottom
                ) {
                    TemplatePicker { template in
                        templatePickerList = nil
                        attempt { try store.addTemplate(template, to: profile.id, list: list) }
                    }
                }
            Button(L10n.string("Add Your Own Template…")) { addTemplateFile(to: profile, list: list) }
        }
        .buttonStyle(.capsule(.secondary))
    }

    private func soundEffectRow(_ effect: EditingProfile.SoundEffect, _ profile: EditingProfile) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            HStack(spacing: AppTheme.Spacing.sm) {
                Button {
                    soundEffectPlayer.replaceCurrentItem(with: AVPlayerItem(url: store.soundEffectURL(effect)))
                    soundEffectPlayer.play()
                } label: {
                    Image(systemName: "play.circle")
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                }
                .buttonStyle(.plain)
                .help(L10n.string("Play"))
                .accessibilityLabel(L10n.string("Play"))
                Text(verbatim: effect.name)
                    .font(.system(size: AppTheme.FontSize.md, weight: AppTheme.FontWeight.medium))
                    .foregroundStyle(AppTheme.Text.primaryColor)
                Spacer(minLength: AppTheme.Spacing.sm)
                Button {
                    attempt { try store.removeSoundEffect(effect.id, from: profile.id) }
                } label: {
                    Image(systemName: "minus.circle")
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.string("Remove"))
            }
            CommittedTextField(text: effect.whenToUse, placeholder: L10n.string("When to use it")) { new in
                attempt {
                    try store.update(profile.id) { profile in
                        guard let index = profile.soundEffects.firstIndex(where: { $0.id == effect.id }) else { return }
                        profile.soundEffects[index].whenToUse = new.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
            }
        }
    }

    private func colorRow(
        _ label: String, _ keyPath: WritableKeyPath<EditingProfile.Brand, String?>, _ profile: EditingProfile
    ) -> some View {
        let hex = profile.brand[keyPath: keyPath]
        return ProfileValueRow(label: label) {
            if let hex {
                Text(verbatim: hex)
                    .font(.system(size: AppTheme.FontSize.sm, design: .monospaced))
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
            }
            ColorPicker(
                label,
                selection: Binding(
                    get: { hex.flatMap(TextStyle.RGBA.init(hex:))?.swiftUIColor ?? .clear },
                    set: { color in
                        let new = String(TextStyle.RGBA(color).hexString.prefix(7))
                        attempt { try store.update(profile.id) { $0.brand[keyPath: keyPath] = new } }
                    }
                ),
                supportsOpacity: false
            )
            .labelsHidden()
            clearButton(isSet: hex != nil) {
                attempt { try store.update(profile.id) { $0.brand[keyPath: keyPath] = nil } }
            }
        }
    }

    private func fontRow(
        _ label: String, _ keyPath: WritableKeyPath<EditingProfile.Brand, String?>, _ profile: EditingProfile
    ) -> some View {
        let font = profile.brand[keyPath: keyPath]
        return ProfileValueRow(label: label) {
            FontPickerField(
                current: font,
                onPreview: { _ in },
                onChange: { new in attempt { try store.update(profile.id) { $0.brand[keyPath: keyPath] = new } } },
                onCancel: {},
                unsetTitle: L10n.key("Default")
            )
            clearButton(isSet: font != nil) {
                attempt { try store.update(profile.id) { $0.brand[keyPath: keyPath] = nil } }
            }
        }
    }

    /// Unset values leave each tool's own default in place.
    private func clearButton(isSet: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(AppTheme.Text.mutedColor)
        }
        .buttonStyle(.plain)
        .opacity(isSet ? 1 : 0)
        .disabled(!isSet)
        .help(L10n.string("Use the default"))
        .accessibilityLabel(L10n.string("Use the default"))
    }

    private func templateRow(
        _ note: EditingProfile.TemplateNote, _ list: EditingProfileStore.TemplateList, _ profile: EditingProfile
    ) -> some View {
        let library = templateCatalog.library
        let template = library?.template(id: note.templateID)
        return HStack(alignment: .top, spacing: AppTheme.Spacing.md) {
            if let template, let library {
                TemplateThumbnail(template: template, library: library)
                    .frame(width: AppTheme.Settings.templateRowThumbnailWidth)
            }
            templateNoteFields(note, list, template: template, library: library, profile)
        }
    }

    private func templateNoteFields(
        _ note: EditingProfile.TemplateNote, _ list: EditingProfileStore.TemplateList, template: MotionTemplate?, library: MotionTemplateLibrary?, _ profile: EditingProfile
    ) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            HStack(spacing: AppTheme.Spacing.sm) {
                Text(verbatim: template?.name ?? note.name)
                    .font(.system(size: AppTheme.FontSize.md, weight: AppTheme.FontWeight.medium))
                    .foregroundStyle(AppTheme.Text.primaryColor)
                if let template, library?.isUserTemplate(template) == true {
                    Text(L10n.string("Your template"))
                        .font(.system(size: AppTheme.FontSize.xs))
                        .foregroundStyle(AppTheme.Text.mutedColor)
                } else if library != nil, template == nil {
                    Text(L10n.string("Missing from the library"))
                        .font(.system(size: AppTheme.FontSize.xs))
                        .foregroundStyle(AppTheme.Status.errorColor)
                }
                Spacer(minLength: AppTheme.Spacing.sm)
                Button {
                    attempt { try store.removeTemplate(note.templateID, from: profile.id, list: list) }
                } label: {
                    Image(systemName: "minus.circle")
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.string("Remove"))
            }
            CommittedTextField(text: note.whenToUse, placeholder: L10n.string("When to use it")) { new in
                attempt {
                    try store.update(profile.id) { profile in
                        guard let index = profile[keyPath: list].firstIndex(where: { $0.templateID == note.templateID }) else { return }
                        profile[keyPath: list][index].whenToUse = new.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
            }
        }
    }

    private func addTemplateFile(to profile: EditingProfile, list: EditingProfileStore.TemplateList) {
        guard let url = TemplateImportPanel.chooseSource() else { return }
        Task {
            do {
                let template = try await templateCatalog.importTemplate(from: url)
                attempt { try store.addTemplate(template, to: profile.id, list: list) }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func addSoundEffects(to profile: EditingProfile) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.title = L10n.string("Add Sound Effects")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let urls = panel.urls
        Task {
            do {
                try await store.importSoundEffects(from: urls, to: profile.id)
                errorMessage = nil
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func attempt(_ work: () throws -> Void) {
        do {
            try work()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// Label on the left, control on the right.
private struct ProfileValueRow<Content: View>: View {
    let label: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Text(verbatim: label)
                .font(.system(size: AppTheme.FontSize.md))
                .foregroundStyle(AppTheme.Text.primaryColor)
            Spacer(minLength: AppTheme.Spacing.lg)
            content()
        }
        .frame(maxWidth: .infinity)
    }
}

/// One editable line per item, with an entry field below that adds a new line on Return.
private struct StringListEditor: View {
    let items: [String]
    let placeholder: String
    let onChange: ([String]) -> Void
    @State private var newItem = String()

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                HStack(spacing: AppTheme.Spacing.sm) {
                    CommittedTextField(text: item) { new in
                        var updated = items
                        let trimmed = new.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.isEmpty { updated.remove(at: index) } else { updated[index] = trimmed }
                        onChange(updated)
                    }
                    Button {
                        var updated = items
                        updated.remove(at: index)
                        onChange(updated)
                    } label: {
                        Image(systemName: "minus.circle")
                            .foregroundStyle(AppTheme.Text.tertiaryColor)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.string("Remove"))
                }
            }
            TextField(placeholder, text: $newItem)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: AppTheme.FontSize.md))
                .onSubmit(add)
        }
    }

    private func add() {
        let trimmed = newItem.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onChange(items + [trimmed])
        newItem = String()
    }
}

private struct ProfileFieldRow<Content: View>: View {
    let label: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            Text(verbatim: label)
                .font(.system(size: AppTheme.FontSize.sm))
                .foregroundStyle(AppTheme.Text.secondaryColor)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A text field that saves when you press Return or click away, not on every keystroke.
private struct CommittedTextField: View {
    let text: String
    var placeholder = String()
    var lineLimit = 1...4
    let onCommit: (String) -> Void
    @State private var draft = String()
    @FocusState private var focused: Bool

    var body: some View {
        TextField(placeholder, text: $draft, axis: .vertical)
            .textFieldStyle(.roundedBorder)
            .font(.system(size: AppTheme.FontSize.md))
            .lineLimit(lineLimit)
            .focused($focused)
            .onAppear { draft = text }
            .onChange(of: text) { _, new in if !focused { draft = new } }
            .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
            .onSubmit(commit)
    }

    private func commit() {
        if draft != text { onCommit(draft) }
    }
}
