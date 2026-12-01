import AppKit
import SwiftUI

/// Editing profiles: how you like your videos cut.
struct ProfilesPane: View {
    @Bindable private var store = EditingProfileStore.shared
    private let templateCatalog = MotionTemplateCatalog.shared
    @State private var selectedID: String?
    @State private var errorMessage: String?
    @State private var pendingDeletion: EditingProfile?
    @State private var pickingTemplate = false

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
            ForEach(profile.templates) { note in
                templateRow(note, profile)
            }
            HStack(spacing: AppTheme.Spacing.sm) {
                Button(L10n.string("Add Template…")) { pickingTemplate = true }
                    .popover(isPresented: $pickingTemplate, arrowEdge: .bottom) {
                        TemplatePicker { template in
                            pickingTemplate = false
                            attempt { try store.addTemplate(template, to: profile.id) }
                        }
                    }
                Button(L10n.string("Add Your Own Template…")) { addTemplateFile(to: profile) }
            }
            .buttonStyle(.capsule(.secondary))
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

    private func templateRow(_ note: EditingProfile.TemplateNote, _ profile: EditingProfile) -> some View {
        let library = templateCatalog.library
        let template = library?.template(id: note.templateID)
        return HStack(alignment: .top, spacing: AppTheme.Spacing.md) {
            if let template, let library {
                TemplateThumbnail(template: template, library: library)
                    .frame(width: AppTheme.Settings.templateRowThumbnailWidth)
            }
            templateNoteFields(note, template: template, library: library, profile)
        }
    }

    private func templateNoteFields(
        _ note: EditingProfile.TemplateNote, template: MotionTemplate?, library: MotionTemplateLibrary?, _ profile: EditingProfile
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
                    attempt { try store.removeTemplate(note.templateID, from: profile.id) }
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
                        guard let index = profile.templates.firstIndex(where: { $0.templateID == note.templateID }) else { return }
                        profile.templates[index].whenToUse = new.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
            }
        }
    }

    private func addTemplateFile(to profile: EditingProfile) {
        guard let url = TemplateImportPanel.chooseSource() else { return }
        Task {
            do {
                let template = try await templateCatalog.importTemplate(from: url)
                attempt { try store.addTemplate(template, to: profile.id) }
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

/// Searches the template library and returns the one picked.
private struct TemplatePicker: View {
    private static let columns = [GridItem(.adaptive(minimum: AppTheme.Settings.templatePickerTileMinWidth), spacing: AppTheme.Spacing.md)]
    let onPick: (MotionTemplate) -> Void
    private let catalog = MotionTemplateCatalog.shared
    @State private var query = String()

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            TextField(L10n.string("Search templates"), text: $query)
                .textFieldStyle(.roundedBorder)
            if let library = catalog.library {
                ScrollView {
                    LazyVGrid(columns: Self.columns, alignment: .leading, spacing: AppTheme.Spacing.md) {
                        ForEach(library.templates.filter { $0.matches(query) }) { template in
                            Button { onPick(template) } label: {
                                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                                    TemplateThumbnail(template: template, library: library)
                                    Text(verbatim: template.name)
                                        .font(.system(size: AppTheme.FontSize.xs, weight: AppTheme.FontWeight.medium))
                                        .foregroundStyle(AppTheme.Text.primaryColor)
                                        .lineLimit(1)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(Text(verbatim: template.description))
                        }
                    }
                }
            } else if catalog.loadFailed {
                Text(L10n.string("Templates could not be loaded."))
                    .font(.system(size: AppTheme.FontSize.sm))
                    .foregroundStyle(AppTheme.Status.errorColor)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(AppTheme.Spacing.md)
        .frame(width: AppTheme.Settings.templatePickerSize.width, height: AppTheme.Settings.templatePickerSize.height)
        .task { await catalog.loadForDisplay() }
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
    let onCommit: (String) -> Void
    @State private var draft = String()
    @FocusState private var focused: Bool

    var body: some View {
        TextField(placeholder, text: $draft, axis: .vertical)
            .textFieldStyle(.roundedBorder)
            .font(.system(size: AppTheme.FontSize.md))
            .lineLimit(1...4)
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
