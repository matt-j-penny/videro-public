import SwiftUI

/// The storyboard sheet: review the agent's planned graphics, or ask the agent to plan them.
struct StoryboardView: View {
    @Environment(EditorViewModel.self) private var editor
    let sheet: StoryboardSheet
    @State private var stills = StoryboardStills()
    @State private var coverSelection = false

    var body: some View {
        let board = editor.storyboard
        let parts = board?.liveParts ?? []
        VStack(spacing: AppTheme.Spacing.zero) {
            header(parts: parts)
            Divider()
            if let board, !parts.isEmpty {
                partList(board: board, parts: parts)
                Divider()
                footer(jobs: board.pendingJobs.count)
            } else if sheet == .brief || hasBrief(board) {
                StoryboardBriefView()
            } else {
                emptyState
                Divider()
                createFooter
            }
        }
        .frame(width: AppTheme.Storyboard.sheetWidth, height: AppTheme.Storyboard.sheetHeight)
        .onDisappear { stills.cancelAll() }
    }

    private func header(parts: [StoryboardPart]) -> some View {
        HStack(spacing: AppTheme.Spacing.md) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                Text(L10n.string("Storyboard"))
                    .font(.system(size: AppTheme.FontSize.lg, weight: AppTheme.FontWeight.semibold))
                if !parts.isEmpty {
                    Text(L10n.string("\(parts.count) graphics, \(parts.count { $0.accepted != nil }) accepted"))
                        .font(.system(size: AppTheme.FontSize.sm))
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                }
            }
            Spacer(minLength: AppTheme.Spacing.zero)
            if editor.agentService.isStreaming {
                ProgressView().controlSize(.small)
                Text(L10n.string("Agent working"))
                    .font(.system(size: AppTheme.FontSize.sm))
                    .foregroundStyle(AppTheme.Text.secondaryColor)
            }
        }
        .padding(.horizontal, AppTheme.Spacing.xl)
        .padding(.vertical, AppTheme.Spacing.md)
    }

    private func partList(board: Storyboard, parts: [StoryboardPart]) -> some View {
        let timeline = editor.timeline(for: board.timelineId)
        let canvas = CGSize(width: max(timeline?.width ?? 1920, 1), height: max(timeline?.height ?? 1080, 1))
        let fps = max(timeline?.fps ?? 30, 1)
        let columns = [GridItem(.adaptive(minimum: AppTheme.Storyboard.cardWidth), spacing: AppTheme.Spacing.lgXl, alignment: .top)]
        return ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.lgXl) {
                if timeline == nil || board.timelineId != editor.activeTimelineId {
                    Text(L10n.string("This storyboard belongs to another timeline."))
                        .font(.system(size: AppTheme.FontSize.sm))
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                }
                LazyVGrid(columns: columns, alignment: .leading, spacing: AppTheme.Spacing.lgXl) {
                    ForEach(parts) { part in
                        let frame = (part.startFrame + part.endFrame) / 2
                        ForEach(part.options.filter { part.replacement(of: $0.id) == nil }) { option in
                            StoryboardOptionCard(
                                option: option,
                                part: part,
                                still: stills.images[frame],
                                stillFailed: stills.failed.contains(frame),
                                canvas: canvas,
                                fps: fps
                            )
                            .onAppear { stills.load(frame: frame, timelineId: board.timelineId, editor: editor) }
                        }
                    }
                }
            }
            .padding(AppTheme.Spacing.xl)
        }
    }

    private func hasBrief(_ board: Storyboard?) -> Bool {
        board.map { $0.timelineId == editor.activeTimelineId && !$0.directions.isEmpty } ?? false
    }

    private var emptyState: some View {
        VStack(spacing: AppTheme.Spacing.lg) {
            Image(systemName: "rectangle.split.3x3")
                .font(.system(size: AppTheme.FontSize.display, weight: AppTheme.FontWeight.light))
                .foregroundStyle(AppTheme.Text.tertiaryColor)
            Text(L10n.string("Plan this video's motion graphics. The agent proposes one frame per graphic, checked against your editing profile, for you to accept, revise or replace."))
                .font(.system(size: AppTheme.FontSize.md))
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .multilineTextAlignment(.center)
                .frame(maxWidth: AppTheme.Export.sheetWidth)
            if editor.validSelectedTimelineRange != nil {
                Toggle(L10n.string("Selected range only"), isOn: $coverSelection)
                    .toggleStyle(.checkbox)
            }
            if !editor.agentService.canStream {
                Text(L10n.string("Connect a model in the Agent panel to create a storyboard."))
                    .font(.system(size: AppTheme.FontSize.sm))
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
            }
        }
        .padding(AppTheme.Spacing.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var createFooter: some View {
        let agentBusy = editor.agentService.isStreaming || !editor.agentService.canStream
        let cover: StoryboardCover = coverSelection && editor.validSelectedTimelineRange != nil ? .selection : .timeline
        return HStack(spacing: AppTheme.Spacing.md) {
            Spacer(minLength: AppTheme.Spacing.zero)
            Button(L10n.string("Close")) { editor.storyboardSheet = nil }
                .keyboardShortcut(.cancelAction)
            Button(L10n.string("Create Storyboard")) { editor.requestStoryboard(cover: cover) }
                .keyboardShortcut(.defaultAction)
                .disabled(agentBusy || editor.timeline.totalFrames == 0)
        }
        .padding(.horizontal, AppTheme.Spacing.xl)
        .padding(.vertical, AppTheme.Spacing.md)
    }

    private func footer(jobs: Int) -> some View {
        let agentBusy = editor.agentService.isStreaming || !editor.agentService.canStream
        return HStack(spacing: AppTheme.Spacing.md) {
            Spacer(minLength: AppTheme.Spacing.zero)
            Button(L10n.string("Close")) { editor.storyboardSheet = nil }
                .keyboardShortcut(.cancelAction)
            Button(jobs == 0 ? L10n.string("Apply Comments") : L10n.string("Apply Comments (\(jobs))")) {
                editor.applyStoryboardComments()
            }
            .keyboardShortcut(.defaultAction)
            .disabled(jobs == 0 || agentBusy)
        }
        .padding(.horizontal, AppTheme.Spacing.xl)
        .padding(.vertical, AppTheme.Spacing.md)
    }
}
