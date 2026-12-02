import SwiftUI

/// Before the board exists: mark passages of the transcript with what the graphic there should be, then ask the agent.
struct StoryboardBriefView: View {
    @Environment(EditorViewModel.self) private var editor
    @State private var transcript: StoryboardTranscript?
    @State private var loadFailure: String?
    @State private var wantsTranscription = false
    @State private var selection: ClosedRange<Int>?
    @State private var instruction = ""
    @State private var template: MotionTemplate?
    @State private var pickingTemplate = false
    @State private var refusal: String?
    @State private var cover: StoryboardCover = .timeline

    private struct LoadRequest: Hashable {
        let revision: Int
        let transcribing: Bool
    }

    private var isForeignBoard: Bool {
        editor.storyboard.map { $0.timelineId != editor.activeTimelineId } ?? false
    }

    private var directions: [StoryboardDirection] {
        isForeignBoard ? [] : editor.storyboard?.directions ?? []
    }

    var body: some View {
        VStack(spacing: AppTheme.Spacing.zero) {
            HStack(spacing: AppTheme.Spacing.zero) {
                transcriptPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                directionsPane
                    .frame(width: AppTheme.Storyboard.briefSidebarWidth)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
            Divider()
            footer
        }
        .task(id: LoadRequest(revision: editor.timelineRenderRevision, transcribing: wantsTranscription)) {
            await load(transcribing: wantsTranscription)
        }
        .task { await MotionTemplateCatalog.shared.loadForDisplay() }
    }

    private func load(transcribing: Bool) async {
        do {
            let loaded = try await editor.storyboardTranscript(transcribing: transcribing)
            guard !Task.isCancelled else { return }
            if loaded.words != transcript?.words { selection = nil }
            transcript = loaded
            loadFailure = nil
        } catch {
            guard !Task.isCancelled else { return }
            loadFailure = (error as? ToolError)?.message ?? error.localizedDescription
        }
        if transcribing { wantsTranscription = false }
    }

    // MARK: Transcript

    @ViewBuilder
    private var transcriptPane: some View {
        if let loadFailure {
            message(loadFailure)
        } else if let transcript {
            VStack(spacing: AppTheme.Spacing.zero) {
                if isForeignBoard {
                    notice(L10n.string("This storyboard belongs to another timeline."))
                }
                if !transcript.skipped.isEmpty {
                    transcribeNotice(hasWords: !transcript.words.isEmpty)
                }
                if transcript.words.isEmpty {
                    message(transcript.skipped.isEmpty
                        ? L10n.string("There are no spoken words on this timeline.")
                        : L10n.string("Transcribe the timeline to mark passages for the storyboard."))
                } else {
                    TranscriptSelectionView(
                        words: transcript.words,
                        marked: directions.compactMap { Self.wordRange(of: $0, in: transcript.words) },
                        selection: $selection
                    )
                }
            }
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private func transcribeNotice(hasWords: Bool) -> some View {
        HStack(spacing: AppTheme.Spacing.md) {
            Text(hasWords
                ? L10n.string("Some clips have no transcript yet.")
                : L10n.string("The timeline has no transcript yet."))
                .font(.system(size: AppTheme.FontSize.sm))
                .foregroundStyle(AppTheme.Text.secondaryColor)
            Spacer(minLength: AppTheme.Spacing.zero)
            if wantsTranscription {
                ProgressView().controlSize(.small)
                Text(L10n.string("Transcribing"))
                    .font(.system(size: AppTheme.FontSize.sm))
                    .foregroundStyle(AppTheme.Text.secondaryColor)
            } else {
                Button(L10n.string("Transcribe")) { wantsTranscription = true }
            }
        }
        .padding(.horizontal, AppTheme.Spacing.xl)
        .padding(.vertical, AppTheme.Spacing.sm)
    }

    private func notice(_ text: String) -> some View {
        Text(text)
            .font(.system(size: AppTheme.FontSize.sm))
            .foregroundStyle(AppTheme.Text.secondaryColor)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, AppTheme.Spacing.xl)
            .padding(.vertical, AppTheme.Spacing.sm)
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.system(size: AppTheme.FontSize.md))
            .foregroundStyle(AppTheme.Text.secondaryColor)
            .multilineTextAlignment(.center)
            .padding(AppTheme.Spacing.xxl)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The words a direction covers, by the same rule as its spoken line.
    static func wordRange(of direction: StoryboardDirection, in words: [StoryboardWord]) -> ClosedRange<Int>? {
        let range = direction.startFrame..<direction.endFrame
        guard let first = words.firstIndex(where: { range.contains($0.startFrame) }),
              let last = words.lastIndex(where: { range.contains($0.startFrame) }) else { return nil }
        return first...last
    }

    // MARK: Directions

    private var directionsPane: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            composer
            Divider()
            if directions.isEmpty {
                Text(L10n.string("Select words in the transcript, then describe the graphic you want there, choose a template, or both. Without directions, the agent plans every graphic itself."))
                    .font(.system(size: AppTheme.FontSize.sm))
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
                Spacer(minLength: AppTheme.Spacing.zero)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                        ForEach(directions) { direction(row: $0) }
                    }
                }
            }
        }
        .padding(AppTheme.Spacing.xl)
    }

    private var composer: some View {
        let fps = editor.timeline.fps
        let selected = selection.flatMap { range in
            transcript.flatMap { range.upperBound < $0.words.count ? Array($0.words[range]) : nil }
        }
        return VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            if let selected, let first = selected.first, let last = selected.last {
                Text(verbatim: "\(StoryboardOptionCard.time(first.startFrame, fps: fps)) – \(StoryboardOptionCard.time(last.endFrame, fps: fps))")
                    .font(.system(size: AppTheme.FontSize.sm).monospacedDigit())
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                Text(verbatim: "“\(selected.map(\.text).joined(separator: " "))”")
                    .font(.system(size: AppTheme.FontSize.sm))
                    .lineLimit(3)
            } else {
                Text(L10n.string("Select words in the transcript."))
                    .font(.system(size: AppTheme.FontSize.sm))
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
            }
            TextField(L10n.string("Describe the graphic"), text: $instruction, axis: .vertical)
                .lineLimit(AppTheme.Storyboard.instructionMinLines...)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: AppTheme.FontSize.sm))
                .onChange(of: instruction) { _, _ in refusal = nil }
            HStack(spacing: AppTheme.Spacing.sm) {
                if let template {
                    templateChip(template.name)
                    Button {
                        self.template = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: AppTheme.FontSize.xs, weight: AppTheme.FontWeight.semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
                    .help(L10n.string("Remove Template"))
                    .accessibilityLabel(L10n.string("Remove Template"))
                }
                Button(template == nil ? L10n.string("Choose Template…") : L10n.string("Change Template…")) {
                    pickingTemplate = true
                }
                .popover(isPresented: $pickingTemplate, arrowEdge: .leading) {
                    TemplatePicker(isPortrait: editor.timeline.height > editor.timeline.width) { picked in
                        template = picked
                        pickingTemplate = false
                    }
                }
            }
            if let refusal {
                Text(refusal)
                    .font(.system(size: AppTheme.FontSize.sm))
                    .foregroundStyle(AppTheme.Status.errorColor)
            }
            HStack {
                Spacer(minLength: AppTheme.Spacing.zero)
                Button(L10n.string("Add Direction"), action: addDirection)
                    .disabled(selected == nil || isForeignBoard
                        || (template == nil && instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }
        .onChange(of: selection) { _, _ in refusal = nil }
        .onChange(of: template) { _, _ in refusal = nil }
    }

    private func addDirection() {
        guard let selection, let words = transcript?.words, selection.upperBound < words.count else { return }
        let start = words[selection.lowerBound].startFrame
        let last = words[selection.upperBound]
        let end = max(last.endFrame, last.startFrame + 1)
        refusal = editor.addStoryboardDirection(over: start..<end, words: words, instruction: instruction, template: template?.id)
        if refusal == nil {
            instruction = ""
            template = nil
            self.selection = nil
        }
    }

    private func direction(row direction: StoryboardDirection) -> some View {
        let stale = transcript.map { !StoryboardWriter.isCurrent(direction, words: $0.words) } ?? false
        return HStack(alignment: .top, spacing: AppTheme.Spacing.sm) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                Text(verbatim: "“\(direction.line)”")
                    .font(.system(size: AppTheme.FontSize.sm))
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .lineLimit(2)
                if let id = direction.template {
                    templateChip(MotionTemplateCatalog.shared.library?.template(id: id)?.name ?? id)
                }
                if !direction.instruction.isEmpty {
                    Text(verbatim: direction.instruction)
                        .font(.system(size: AppTheme.FontSize.sm))
                }
                if stale {
                    Text(L10n.string("The words here changed. Remove this direction and mark the passage again."))
                        .font(.system(size: AppTheme.FontSize.xs))
                        .foregroundStyle(AppTheme.Status.warningColor)
                }
            }
            Spacer(minLength: AppTheme.Spacing.zero)
            Button {
                editor.removeStoryboardDirection(direction.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: AppTheme.FontSize.xs, weight: AppTheme.FontWeight.semibold))
                    .frame(width: AppTheme.IconSize.sm, height: AppTheme.IconSize.sm)
            }
            .buttonStyle(.plain)
            .foregroundStyle(AppTheme.Text.tertiaryColor)
            .help(L10n.string("Remove Direction"))
            .accessibilityLabel(L10n.string("Remove Direction"))
        }
        .padding(AppTheme.Spacing.smMd)
        .background(RoundedRectangle(cornerRadius: AppTheme.Radius.sm).fill(AppTheme.Background.raisedColor))
    }

    private func templateChip(_ name: String) -> some View {
        Label {
            Text(verbatim: name).lineLimit(1)
        } icon: {
            Image(systemName: "square.on.square")
        }
        .font(.system(size: AppTheme.FontSize.xs, weight: AppTheme.FontWeight.medium))
        .padding(.horizontal, AppTheme.Spacing.sm)
        .padding(.vertical, AppTheme.Spacing.xxs)
        .background(Capsule().fill(AppTheme.Accent.primary.opacity(AppTheme.Opacity.faint)))
    }

    // MARK: Footer

    private var availableCovers: [StoryboardCover] {
        var covers: [StoryboardCover] = [.timeline]
        if editor.validSelectedTimelineRange != nil { covers.append(.selection) }
        if !directions.isEmpty { covers.append(.directions) }
        return covers
    }

    private var effectiveCover: StoryboardCover {
        availableCovers.contains(cover) ? cover : .timeline
    }

    private var footer: some View {
        let hasStale = transcript.map { words in directions.contains { !StoryboardWriter.isCurrent($0, words: words.words) } } ?? false
        let agentBusy = editor.agentService.isStreaming || !editor.agentService.canStream
        return HStack(spacing: AppTheme.Spacing.md) {
            Picker(L10n.string("Cover"), selection: Binding(get: { effectiveCover }, set: { cover = $0 })) {
                ForEach(availableCovers, id: \.self) { cover in
                    switch cover {
                    case .timeline: Text(L10n.string("Whole video")).tag(cover)
                    case .selection: Text(L10n.string("Selected range")).tag(cover)
                    case .directions: Text(L10n.string("Only my directions")).tag(cover)
                    }
                }
            }
            .pickerStyle(.menu)
            .fixedSize()
            if !editor.agentService.canStream {
                Text(L10n.string("Connect a model in the Agent panel to create a storyboard."))
                    .font(.system(size: AppTheme.FontSize.sm))
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
            } else if hasStale {
                Text(L10n.string("Update the directions whose words changed."))
                    .font(.system(size: AppTheme.FontSize.sm))
                    .foregroundStyle(AppTheme.Status.warningColor)
            }
            Spacer(minLength: AppTheme.Spacing.zero)
            Button(L10n.string("Close")) { editor.storyboardSheet = nil }
                .keyboardShortcut(.cancelAction)
            Button(L10n.string("Create Storyboard")) { editor.requestStoryboard(cover: effectiveCover) }
                .keyboardShortcut(.defaultAction)
                .disabled(agentBusy || hasStale || editor.timeline.totalFrames == 0)
        }
        .padding(.horizontal, AppTheme.Spacing.xl)
        .padding(.vertical, AppTheme.Spacing.md)
    }
}
