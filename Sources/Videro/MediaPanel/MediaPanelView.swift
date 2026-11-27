import SwiftUI

enum MediaPanelSection: String, CaseIterable {
    case media = "Media"
    case templates = "Templates"
    case index = "Index"
    case captions = "Captions"
    case audio = "Audio"

    var title: String {
        switch self {
        case .media: L10n.key("Media")
        case .templates: L10n.key("Templates")
        case .index: L10n.key("Index")
        case .captions: L10n.key("Captions")
        case .audio: L10n.key("Audio")
        }
    }
}

struct MediaPanelView: View {
    @Environment(EditorViewModel.self) private var editor
    @State private var section: MediaPanelSection = .media
    @State private var indexSection: IndexBrowserSection = .transcript
    @State private var indexTranscript: EditorViewModel.TimelineTranscriptDocument?
    @State private var indexSource: TranscriptIndexSource = .automatic

    var body: some View {
        VStack(spacing: AppTheme.Spacing.zero) {
            TitleTabBar(
                titleKeys: MediaPanelSection.allCases.map(\.title),
                selected: section.title
            ) { key in
                guard let match = MediaPanelSection.allCases.first(where: { $0.title == key }) else { return }
                editor.collapseMediaPanelSearch()
                withAnimation(.easeInOut(duration: AppTheme.Anim.transition)) {
                    section = match
                }
            }

            Group {
                switch section {
                case .media: MediaTab()
                case .templates: TemplatesTab()
                case .index:
                    IndexTab(
                        section: $indexSection,
                        transcript: $indexTranscript,
                        source: $indexSource
                    )
                case .captions:
                    CaptionTab(onGeneratedCaptions: { _ in
                        indexSection = .transcript
                        indexSource = .automatic
                        selectSection(.index)
                    })
                case .audio: AudioPanelTab()
                }
            }
            .padding(
                .top,
                section == .media ? AppTheme.Spacing.md : AppTheme.Spacing.zero
            )
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
        .onChange(of: editor.mediaPanelShowMediaTabTick) { _, _ in
            selectSection(.media)
        }
        .onChange(of: editor.mediaPanelSearchFocusTick) { _, _ in
            if section != .media, section != .index {
                selectSection(.media)
            }
        }
        .onChange(of: editor.timelineRenderRevision) { _, _ in
            indexTranscript = nil
        }
        .onChange(of: editor.activeTimelineId) { _, _ in
            indexSource = .automatic
        }
    }

    private func selectSection(_ newSection: MediaPanelSection) {
        withAnimation(.easeInOut(duration: AppTheme.Anim.transition)) {
            section = newSection
        }
    }
}
