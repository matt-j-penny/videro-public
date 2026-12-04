import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct TemplatesTab: View {
    @Environment(EditorViewModel.self) private var editor
    @AppStorage("starredMotionTemplateIDs") private var starredStorage = ""
    private let catalog = MotionTemplateCatalog.shared
    private let profiles = EditingProfileStore.shared
    @State private var errorMessage: String?
    @State private var query = ""
    @State private var previewedID: MotionTemplate.ID?
    @State private var editedTemplate: MotionTemplate?
    @FocusState private var searchFocused: Bool

    private let columns = [
        GridItem(.adaptive(minimum: AppTheme.TemplatesPanel.tileMinWidth), spacing: AppTheme.Spacing.sm)
    ]

    var body: some View {
        VStack(spacing: AppTheme.Spacing.md) {
            HStack(spacing: AppTheme.Spacing.xs) {
                PanelSearchField(
                    text: $query,
                    focus: $searchFocused,
                    onClear: { query = "" },
                    onExit: { searchFocused = false }
                )
                Button(action: importTemplate) {
                    Image(systemName: "plus")
                        .font(.system(size: AppTheme.FontSize.sm, weight: AppTheme.FontWeight.medium))
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                        .frame(width: AppTheme.IconSize.md, height: AppTheme.IconSize.md)
                }
                .buttonStyle(.plain)
                .disabled(catalog.library == nil)
                .help(L10n.string("Add your own template"))
                .accessibilityLabel(L10n.string("Add your own template"))
            }
            .padding(.horizontal, AppTheme.Spacing.md)

            if let library = catalog.library {
                grid(library)
            } else if catalog.loadFailed {
                message(L10n.string("Templates unavailable."))
            } else {
                Spacer()
            }
        }
        .padding(.top, AppTheme.Spacing.md)
        .task { await catalog.loadForDisplay() }
        .sheet(item: $editedTemplate) { template in
            TemplateDetailsSheet(template: template) { name, description in
                updateUserTemplate(template, name: name, description: description)
            }
        }
        .alert(
            L10n.string("Template not changed"),
            isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
        ) {
            Button(L10n.string("OK")) { errorMessage = nil }
        } message: {
            Text(verbatim: errorMessage ?? "")
        }
    }

    private func importTemplate() {
        guard let url = TemplateImportPanel.chooseSource() else { return }
        Task {
            do {
                let template = try await catalog.importTemplate(from: url)
                query = ""
                previewedID = template.id
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func updateUserTemplate(_ template: MotionTemplate, name: String, description: String) {
        Task {
            do {
                _ = try await catalog.updateUserTemplate(id: template.id, name: name, description: description)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func removeUserTemplate(_ template: MotionTemplate) {
        Task {
            do {
                try await catalog.removeUserTemplate(id: template.id)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func addToTimeline(_ template: MotionTemplate) {
        Task {
            do {
                try await editor.addTemplate(template)
            } catch {
                Log.editor.error("add template failed id=\(template.id): \(Log.detail(error))")
                editor.mediaPanelToast = MediaPanelToast(message: L10n.string("Couldn't add \(template.name) to the timeline."))
            }
        }
    }

    private func toggleInActiveProfile(_ template: MotionTemplate) {
        guard let profile = profiles.activeProfile else { return }
        do {
            if profile.templates.contains(where: { $0.templateID == template.id }) {
                try profiles.removeTemplate(template.id, from: profile.id)
            } else {
                try profiles.addTemplate(template, to: profile.id)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @ViewBuilder
    private func grid(_ library: MotionTemplateLibrary) -> some View {
        let starred = starredIDs
        let activeProfile = profiles.activeProfile
        let inProfile = Set(activeProfile?.templates.map(\.templateID) ?? [])
        let matches = library.templates.filter { $0.matches(query) }
        let templates = matches.filter { starred.contains($0.id) } + matches.filter { !starred.contains($0.id) }
        if templates.isEmpty {
            message(L10n.string("No templates found."))
        } else {
            ScrollView {
                LazyVGrid(columns: columns, alignment: .leading, spacing: AppTheme.Spacing.md) {
                    ForEach(templates) { template in
                        TemplateTile(
                            template: template,
                            library: library,
                            isPreviewed: previewedID == template.id,
                            isStarred: starred.contains(template.id),
                            profileName: activeProfile?.name,
                            isInProfile: inProfile.contains(template.id),
                            onToggleStar: { toggleStar(template.id) },
                            onToggleProfile: { toggleInActiveProfile(template) },
                            onAddToChat: {
                                editor.agentService.attachMention(for: template, htmlURL: library.pageURL(for: template))
                            },
                            onAddToTimeline: { addToTimeline(template) }
                        )
                        .onTapGesture { previewedID = template.id }
                        .contextMenu {
                            Button(L10n.string("Add to Timeline")) { addToTimeline(template) }
                            if library.isUserTemplate(template) {
                                Button(L10n.string("Edit Details…")) { editedTemplate = template }
                                Button(L10n.string("Remove from Library"), role: .destructive) {
                                    removeUserTemplate(template)
                                }
                            }
                        }
                        .popover(isPresented: previewBinding(template.id)) {
                            TemplatePreviewCard(template: template, library: library)
                        }
                    }
                }
                .padding(.horizontal, AppTheme.Spacing.md)
                .padding(.bottom, AppTheme.Spacing.md)
            }
        }
    }

    private var starredIDs: Set<String> {
        Set(starredStorage.split(separator: "\n").map(String.init))
    }

    private func toggleStar(_ id: String) {
        var ids = starredIDs
        if ids.remove(id) == nil { ids.insert(id) }
        starredStorage = ids.sorted().joined(separator: "\n")
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.system(size: AppTheme.FontSize.sm))
            .foregroundStyle(AppTheme.Text.tertiaryColor)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func previewBinding(_ id: MotionTemplate.ID) -> Binding<Bool> {
        Binding(
            get: { previewedID == id },
            set: { shown in
                if !shown, previewedID == id { previewedID = nil }
            }
        )
    }
}

private struct TemplateTile: View {
    let template: MotionTemplate
    let library: MotionTemplateLibrary
    let isPreviewed: Bool
    let isStarred: Bool
    /// The active profile's name; nil when there is none.
    let profileName: String?
    let isInProfile: Bool
    let onToggleStar: () -> Void
    let onToggleProfile: () -> Void
    let onAddToChat: () -> Void
    let onAddToTimeline: () -> Void

    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            TemplateThumbnail(template: template, library: library, isSelected: isPreviewed)
            .overlay(alignment: .topLeading) {
                if isStarred || isHovering {
                    TileOverlayButton(
                        systemImage: isStarred ? "star.fill" : "star",
                        help: isStarred ? L10n.string("Unstar") : L10n.string("Star"),
                        action: onToggleStar
                    )
                }
            }
            .overlay(alignment: .topTrailing) {
                if isHovering {
                    TileOverlayButton(systemImage: "bubble.left", help: L10n.string("Add to chat"), action: onAddToChat)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if isHovering {
                    TileOverlayButton(systemImage: "plus.rectangle.on.rectangle", help: L10n.string("Add to Timeline"), action: onAddToTimeline)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let profileName, isInProfile || isHovering {
                    TileOverlayButton(
                        systemImage: isInProfile ? "person.crop.circle.fill.badge.checkmark" : "person.crop.circle.badge.plus",
                        help: isInProfile
                            ? L10n.string("Remove from \(profileName)")
                            : L10n.string("Add to \(profileName)"),
                        action: onToggleProfile
                    )
                }
            }

            Text(verbatim: template.name)
                .font(.system(size: AppTheme.FontSize.xxs, weight: AppTheme.FontWeight.medium))
                .foregroundStyle(AppTheme.Text.primaryColor)
                .lineLimit(1)
                .padding(.horizontal, AppTheme.Spacing.xs)
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.easeOut(duration: AppTheme.Anim.hover)) { isHovering = hovering }
        }
        .help(Text(verbatim: template.description))
    }
}

/// A template's thumbnail in a 16:9 frame that plays the template while the pointer rests on it.
struct TemplateThumbnail: View {
    let template: MotionTemplate
    let library: MotionTemplateLibrary
    var isSelected = false
    @State private var image: CGImage?
    @State private var isHovering = false
    @State private var isPlaying = false

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                AppTheme.Background.previewCanvasColor
                if let image, !isPlaying {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                }
                if isPlaying {
                    let width = CGFloat(max(template.technical.width, 1))
                    let height = CGFloat(max(template.technical.height, 1))
                    let zoom = min(proxy.size.width / width, proxy.size.height / height)
                    TemplatePreviewView(
                        pageURL: library.pageURL(for: template),
                        readAccessURL: library.root(for: template),
                        zoom: zoom,
                        passesClicksThrough: true
                    )
                    .frame(width: width * zoom, height: height * zoom)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                .strokeBorder(
                    isSelected ? AppTheme.Accent.primary : AppTheme.Border.subtleColor,
                    lineWidth: isSelected ? AppTheme.BorderWidth.thick : AppTheme.BorderWidth.hairline
                )
        )
        .onHover { isHovering = $0 }
        .task(id: library.thumbnailURL(for: template)) {
            image = await MotionTemplateLibrary.thumbnail(at: library.thumbnailURL(for: template))
        }
        .task(id: isHovering) {
            guard isHovering else { isPlaying = false; return }
            try? await Task.sleep(for: AppTheme.Anim.templateHoverPlayDelay)
            if !Task.isCancelled { isPlaying = true }
        }
    }
}

private struct TileOverlayButton: View {
    let systemImage: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: AppTheme.FontSize.xs, weight: AppTheme.FontWeight.semibold))
                .foregroundStyle(AppTheme.MediaOverlay.primaryColor)
                .frame(width: AppTheme.IconSize.smMd, height: AppTheme.IconSize.smMd)
        }
        .buttonStyle(.plain)
        .background(AppTheme.MediaOverlay.backgroundColor.opacity(AppTheme.Opacity.strong), in: .circle)
        .overlay(Circle().strokeBorder(
            AppTheme.MediaOverlay.primaryColor.opacity(AppTheme.Opacity.muted),
            lineWidth: AppTheme.BorderWidth.hairline
        ))
        .padding(AppTheme.Spacing.xs)
        .transition(.opacity)
        .help(help)
    }
}

private struct TemplatePreviewCard: View {
    let template: MotionTemplate
    let library: MotionTemplateLibrary

    private var zoom: CGFloat {
        AppTheme.TemplatesPanel.previewLongSide
            / CGFloat(max(template.technical.width, template.technical.height))
    }

    var body: some View {
        let width = CGFloat(template.technical.width) * zoom
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            TemplatePreviewView(
                pageURL: library.pageURL(for: template),
                readAccessURL: library.root(for: template),
                zoom: zoom
            )
            .frame(width: width, height: CGFloat(template.technical.height) * zoom)
            .background(AppTheme.Background.previewCanvasColor)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))

            Text(verbatim: template.name)
                .font(.system(size: AppTheme.FontSize.sm, weight: AppTheme.FontWeight.semibold))
                .foregroundStyle(AppTheme.Text.primaryColor)
            Text(verbatim: template.description)
                .font(.system(size: AppTheme.FontSize.xs))
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: width, alignment: .leading)
        .padding(AppTheme.Spacing.mdLg)
    }
}

/// Chooses an HTML file, or a folder holding the page and its assets, to add as the user's own template.
@MainActor
enum TemplateImportPanel {
    static func chooseSource() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.html]
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.title = L10n.string("Add Your Own Template")
        panel.message = L10n.string("Choose an HTML file, or a folder that holds the page and its assets.")
        return panel.runModal() == .OK ? panel.url : nil
    }
}

/// Names one of the user's own templates and says when to use it, which the AI agent reads to pick it.
private struct TemplateDetailsSheet: View {
    let template: MotionTemplate
    let onSave: (_ name: String, _ description: String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var description: String

    init(template: MotionTemplate, onSave: @escaping (_ name: String, _ description: String) -> Void) {
        self.template = template
        self.onSave = onSave
        _name = State(initialValue: template.name)
        _description = State(initialValue: template.description)
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            Text(L10n.string("Template Details"))
                .font(.system(size: AppTheme.FontSize.lg, weight: AppTheme.FontWeight.semibold))
            TextField(L10n.string("Name"), text: $name)
            TextField(
                L10n.string("When to use it, for example: a stat that should land hard"),
                text: $description,
                axis: .vertical
            )
            .lineLimit(3...8)
            HStack {
                Spacer()
                Button(L10n.string("Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(L10n.string("Save")) {
                    onSave(trimmedName, description.trimmingCharacters(in: .whitespacesAndNewlines))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedName.isEmpty)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(AppTheme.Spacing.lg)
        .frame(width: AppTheme.TemplatesPanel.detailsSheetWidth)
    }
}
