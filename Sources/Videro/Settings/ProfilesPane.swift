import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Editing profiles: how you like your videos cut, in the same sections as a video manifest.
struct ProfilesPane: View {
    @Bindable private var store = EditingProfileStore.shared
    @State private var selectedID: String?
    @State private var errorMessage: String?
    @State private var pendingDeletion: EditingProfile?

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
                Text(L10n.string("No profiles yet. Create one, or import a video manifest (manifest.json)."))
                    .font(.system(size: AppTheme.FontSize.md))
                    .foregroundStyle(AppTheme.Text.secondaryColor)
            }
        }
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
                attempt { selectedID = try store.add(.starter(name: L10n.string("New Profile"))).id }
            }
            Button(L10n.string("Import Manifest…"), action: importManifest)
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
        ForEach(profile.orderedSectionKeys, id: \.self) { key in
            if let value = profile.sections[key] {
                SettingsSection(title: EditingProfile.label(for: key)) {
                    JSONFields(value: value, path: []) { path, new in
                        attempt { try store.update(profile.id) { $0.sections[key]?.set(new, at: path) } }
                    }
                }
            }
        }
        ForEach(profile.variants.keys.sorted(), id: \.self) { key in
            if let value = profile.variants[key] {
                SettingsSection(title: "\(L10n.string("Variant")): \(EditingProfile.label(for: key))") {
                    JSONFields(value: value, path: []) { path, new in
                        attempt { try store.update(profile.id) { $0.variants[key]?.set(new, at: path) } }
                    }
                }
            }
        }
    }

    private func importManifest() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.title = L10n.string("Import Video Manifest")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt { selectedID = try store.importManifest(at: url).id }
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

/// A form for any JSON value: text, numbers and switches for simple values, one-per-line lists,
/// nested groups for objects, and raw JSON only for the shapes a form can't show.
private struct JSONFields: View {
    let value: JSONValue
    let path: [JSONValue.PathStep]
    let onChange: ([JSONValue.PathStep], JSONValue) -> Void

    var body: some View {
        switch value {
        case .object(let object):
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                ForEach(object.keys.sorted(), id: \.self) { key in
                    field(EditingProfile.label(for: key), object[key] ?? .null, path + [.key(key)])
                }
            }
        default:
            field(String(), value, path)
        }
    }

    private func field(_ label: String, _ value: JSONValue, _ path: [JSONValue.PathStep]) -> AnyView {
        switch value {
        case .string(let text):
            return AnyView(ProfileFieldRow(label: label) {
                CommittedTextField(text: text) { onChange(path, .string($0)) }
            })
        case .number(let number):
            return AnyView(ProfileFieldRow(label: label) {
                CommittedTextField(text: number.rounded() == number ? String(Int(number)) : String(number)) { new in
                    if let parsed = Double(new.trimmingCharacters(in: .whitespaces)) { onChange(path, .number(parsed)) }
                }
                .frame(maxWidth: 120)
            })
        case .bool(let flag):
            return AnyView(ProfileFieldRow(label: label) {
                Toggle(String(), isOn: Binding(get: { flag }, set: { onChange(path, .bool($0)) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .accessibilityLabel(label)
            })
        case .null:
            return AnyView(ProfileFieldRow(label: label) {
                CommittedTextField(text: String()) { if !$0.isEmpty { onChange(path, .string($0)) } }
            })
        case .array(let items) where items.allSatisfy({ if case .string = $0 { true } else { false } }):
            let lines = items.compactMap { item -> String? in if case .string(let text) = item { text } else { nil } }
            return AnyView(ProfileFieldRow(label: label, hint: L10n.string("One per line")) {
                CommittedTextEditor(text: lines.joined(separator: "\n")) { new in
                    let kept = new.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    onChange(path, .array(kept.map(JSONValue.string)))
                }
            })
        case .object:
            return AnyView(VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                Text(verbatim: label)
                    .font(.system(size: AppTheme.FontSize.md, weight: AppTheme.FontWeight.medium))
                    .foregroundStyle(AppTheme.Text.primaryColor)
                JSONFields(value: value, path: path, onChange: onChange)
                    .padding(.leading, AppTheme.Spacing.lg)
            })
        case .array:
            return AnyView(ProfileFieldRow(label: label, hint: L10n.string("Advanced: edited as JSON")) {
                CommittedTextEditor(text: Self.prettyJSON(value), monospaced: true) { new in
                    if let data = new.data(using: .utf8),
                       let parsed = try? JSONDecoder().decode(JSONValue.self, from: data),
                       case .array = parsed {
                        onChange(path, parsed)
                    }
                }
            })
        }
    }

    private static func prettyJSON(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? encoder.encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }
}

private struct ProfileFieldRow<Content: View>: View {
    let label: String
    var hint: String?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            if !label.isEmpty {
                HStack(spacing: AppTheme.Spacing.sm) {
                    Text(verbatim: label)
                        .font(.system(size: AppTheme.FontSize.sm))
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                    if let hint {
                        Text(verbatim: hint)
                            .font(.system(size: AppTheme.FontSize.xs))
                            .foregroundStyle(AppTheme.Text.mutedColor)
                    }
                }
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A text field that saves when you press Return or click away, not on every keystroke.
private struct CommittedTextField: View {
    let text: String
    let onCommit: (String) -> Void
    @State private var draft = String()
    @FocusState private var focused: Bool

    var body: some View {
        TextField(String(), text: $draft, axis: .vertical)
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

private struct CommittedTextEditor: View {
    let text: String
    var monospaced = false
    let onCommit: (String) -> Void
    @State private var draft = String()
    @FocusState private var focused: Bool

    var body: some View {
        TextEditor(text: $draft)
            .font(.system(size: AppTheme.FontSize.md, design: monospaced ? .monospaced : .default))
            .scrollContentBackground(.hidden)
            .padding(AppTheme.Spacing.sm)
            .frame(minHeight: monospaced ? 120 : 64, maxHeight: monospaced ? 260 : 140)
            .background(AppTheme.Background.baseColor.opacity(AppTheme.Opacity.medium))
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
            .focused($focused)
            .onAppear { draft = text }
            .onChange(of: text) { _, new in if !focused { draft = new } }
            .onChange(of: focused) { _, isFocused in if !isFocused, draft != text { onCommit(draft) } }
    }
}
