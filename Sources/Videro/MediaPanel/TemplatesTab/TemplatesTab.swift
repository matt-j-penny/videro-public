import SwiftUI

struct TemplatesTab: View {
    private enum Phase: Equatable {
        case loading
        case loaded(MotionTemplateLibrary)
        case failed
    }

    @State private var phase: Phase = .loading
    @State private var query = ""
    @State private var previewedID: MotionTemplate.ID?
    @FocusState private var searchFocused: Bool

    private let columns = [
        GridItem(.adaptive(minimum: AppTheme.TemplatesPanel.tileMinWidth), spacing: AppTheme.Spacing.sm)
    ]

    var body: some View {
        VStack(spacing: AppTheme.Spacing.md) {
            PanelSearchField(
                text: $query,
                focus: $searchFocused,
                onClear: { query = "" },
                onExit: { searchFocused = false }
            )
            .padding(.horizontal, AppTheme.Spacing.md)

            switch phase {
            case .loading:
                Spacer()
            case .loaded(let library):
                grid(library)
            case .failed:
                message(L10n.string("Templates unavailable."))
            }
        }
        .padding(.top, AppTheme.Spacing.md)
        .task {
            guard phase == .loading else { return }
            do {
                phase = .loaded(try await MotionTemplateLibrary.load())
            } catch {
                Log.app.error("template catalog failed to load: \(Log.detail(error))")
                phase = .failed
            }
        }
    }

    @ViewBuilder
    private func grid(_ library: MotionTemplateLibrary) -> some View {
        let templates = library.templates.filter { $0.matches(query) }
        if templates.isEmpty {
            message(L10n.string("No templates found."))
        } else {
            ScrollView {
                LazyVGrid(columns: columns, alignment: .leading, spacing: AppTheme.Spacing.md) {
                    ForEach(templates) { template in
                        TemplateTile(
                            template: template,
                            thumbnailURL: library.thumbnailURL(for: template),
                            isPreviewed: previewedID == template.id
                        )
                        .onTapGesture { previewedID = template.id }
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
    let thumbnailURL: URL
    let isPreviewed: Bool

    @State private var thumbnail: CGImage?

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            ZStack {
                AppTheme.Background.previewCanvasColor
                if let thumbnail {
                    Image(decorative: thumbnail, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                }
            }
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                    .strokeBorder(
                        isPreviewed ? AppTheme.Accent.primary : AppTheme.Border.subtleColor,
                        lineWidth: isPreviewed ? AppTheme.BorderWidth.thick : AppTheme.BorderWidth.hairline
                    )
            )

            Text(verbatim: template.name)
                .font(.system(size: AppTheme.FontSize.xxs, weight: AppTheme.FontWeight.medium))
                .foregroundStyle(AppTheme.Text.primaryColor)
                .lineLimit(1)
                .padding(.horizontal, AppTheme.Spacing.xs)
        }
        .contentShape(Rectangle())
        .help(Text(verbatim: template.description))
        .task {
            thumbnail = await MotionTemplateLibrary.thumbnail(at: thumbnailURL)
        }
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
                readAccessURL: library.root,
                zoom: zoom
            )
            .frame(width: width, height: CGFloat(template.technical.height) * zoom)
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
