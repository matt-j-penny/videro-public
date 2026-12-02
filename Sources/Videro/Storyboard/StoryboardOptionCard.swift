import SwiftUI

/// One storyboard graphic: its frame, Accept / Revise / New Idea, and the revise note the agent acts on.
struct StoryboardOptionCard: View {
    @Environment(EditorViewModel.self) private var editor
    let option: StoryboardOption
    let part: StoryboardPart
    let still: CGImage?
    let stillFailed: Bool
    let canvas: CGSize
    let fps: Int

    @State private var note = ""
    @FocusState private var noteFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
            header
            if !part.line.isEmpty {
                Text(verbatim: "“\(part.line)”")
                    .font(.system(size: AppTheme.FontSize.sm))
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .lineLimit(2, reservesSpace: true)
            }
            if let instruction = editor.storyboard?.directions.first(where: { $0.id == part.direction })?.instruction,
               !instruction.isEmpty {
                Text(L10n.string("Your direction: \(instruction)"))
                    .font(.system(size: AppTheme.FontSize.xs))
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
                    .lineLimit(2)
            }
            StoryboardFrameView(image: still, failed: stillFailed, overlay: option.overlay, zoom: option.zoom, canvas: canvas)
            HStack(spacing: AppTheme.Spacing.xs) {
                verdictButton(.accept, title: L10n.string("Accept"), symbol: "checkmark")
                verdictButton(.revise, title: L10n.string("Revise"), symbol: "pencil")
                verdictButton(.newIdea, title: L10n.string("New Idea"), symbol: "sparkles")
            }
            if option.verdict == .revise {
                TextField(L10n.string("What should change?"), text: $note, axis: .vertical)
                    .lineLimit(AppTheme.Storyboard.noteMinLines...)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: AppTheme.FontSize.sm))
                    .focused($noteFocused)
                    .onSubmit(commitNote)
                    .onChange(of: noteFocused) { _, focused in if !focused { commitNote() } }
                    .onDisappear(perform: commitNote)
            }
        }
        .padding(AppTheme.Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                .fill(AppTheme.Background.raisedColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                .strokeBorder(
                    option.verdict.map(Self.color) ?? AppTheme.Border.subtleColor,
                    lineWidth: option.verdict == nil ? AppTheme.BorderWidth.thin : AppTheme.BorderWidth.thick
                )
        )
        .onAppear { note = option.note }
        .onChange(of: option.note) { _, saved in if !noteFocused { note = saved } }
    }

    private var header: some View {
        HStack(spacing: AppTheme.Spacing.smMd) {
            Text(verbatim: part.id)
                .font(.system(size: AppTheme.FontSize.md, weight: AppTheme.FontWeight.bold).monospaced())
            Text(verbatim: "\(Self.time(part.startFrame, fps: fps)) – \(Self.time(part.endFrame, fps: fps))")
                .font(.system(size: AppTheme.FontSize.sm).monospacedDigit())
                .foregroundStyle(AppTheme.Text.secondaryColor)
            Spacer(minLength: AppTheme.Spacing.zero)
            if option.round > 1 {
                Text(L10n.string("Round \(option.round)"))
                    .font(.system(size: AppTheme.FontSize.xs))
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
            }
        }
    }

    @ViewBuilder
    private func verdictButton(_ verdict: StoryboardVerdict, title: String, symbol: String) -> some View {
        let selected = option.verdict == verdict
        let button = Button {
            commitNote()
            editor.toggleStoryboardVerdict(verdict, for: option.id)
            if verdict == .revise, !selected { noteFocused = true }
        } label: {
            Label(title, systemImage: symbol)
                .font(.system(size: AppTheme.FontSize.sm, weight: selected ? AppTheme.FontWeight.semibold : AppTheme.FontWeight.regular))
                .frame(maxWidth: .infinity)
        }
        .tint(Self.color(verdict))
        .accessibilityAddTraits(selected ? .isSelected : [])
        if selected {
            button.buttonStyle(.borderedProminent)
        } else {
            button.buttonStyle(.bordered)
        }
    }

    private func commitNote() {
        guard option.verdict == .revise else { return }
        editor.setStoryboardNote(note, for: option.id)
    }

    private static func color(_ verdict: StoryboardVerdict) -> Color {
        switch verdict {
        case .accept: AppTheme.Status.successColor
        case .revise: AppTheme.Status.warningColor
        case .newIdea: AppTheme.Accent.primary
        }
    }

    static func time(_ frame: Int, fps: Int) -> String {
        let seconds = frame / max(fps, 1)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
