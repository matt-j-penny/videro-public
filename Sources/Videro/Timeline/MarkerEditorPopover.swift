import SwiftUI
struct MarkerEditorPopover: View {
    @Environment(EditorViewModel.self) private var editor
    let marker: TimelineMarker
    let fps: Int
    let onPreview: (TimelineMarker) -> Void
    /// Reports uncommitted edits, or nil once they are committed or deliberately dropped.
    let onDraftChange: (TimelineMarker?) -> Void
    let onDismiss: () -> Void
    /// Returns key focus to the timeline window so the next shortcut reaches the editor.
    let onReturnFocus: () -> Void
    @State private var draft: TimelineMarker
    @FocusState private var commentsFocused: Bool
    init(
        marker: TimelineMarker,
        fps: Int,
        onPreview: @escaping (TimelineMarker) -> Void,
        onDraftChange: @escaping (TimelineMarker?) -> Void,
        onDismiss: @escaping () -> Void,
        onReturnFocus: @escaping () -> Void
    ) {
        self.marker = marker
        self.fps = fps
        self.onPreview = onPreview
        self.onDraftChange = onDraftChange
        self.onDismiss = onDismiss
        self.onReturnFocus = onReturnFocus
        _draft = State(initialValue: marker)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            Grid(alignment: .topLeading, horizontalSpacing: AppTheme.Spacing.sm, verticalSpacing: AppTheme.Spacing.md) {
                GridRow {
                    fieldLabel(L10n.string("Time"))
                    timeField(\.startFrame)
                    fieldLabel(L10n.string("Duration"))
                    timeField(\.durationFrames)
                }
                GridRow {
                    fieldLabel(L10n.string("Name"))
                    TextField(L10n.string("Marker name"), text: $draft.name)
                        .textFieldStyle(.plain)
                        .padding(.horizontal, AppTheme.Spacing.sm)
                        .editorValueField(fill: AppTheme.Background.raisedColor)
                        .gridCellColumns(3)
                }
                GridRow {
                    fieldLabel(L10n.string("Comments"))
                    TextField(L10n.string("Add a comment"), text: $draft.comment, axis: .vertical)
                        .textFieldStyle(.plain)
                        .focused($commentsFocused)
                        .font(.system(size: AppTheme.FontSize.sm))
                        .lineLimit(3, reservesSpace: true)
                        .frame(height: AppTheme.TimelineMarker.commentsHeight)
                        .padding(.horizontal, AppTheme.Spacing.sm)
                        .editorValueField(
                            minHeight: AppTheme.TimelineMarker.commentsHeight,
                            fill: AppTheme.Background.raisedColor
                        )
                        .gridCellColumns(3)
                }
                GridRow {
                    fieldLabel(L10n.string("Color"))
                    MarkerColorPicker(selection: draft.color) { draft.color = $0; onPreview(draft) }
                    .gridCellColumns(3)
                }
            }
            HStack(spacing: AppTheme.Spacing.sm) {
                Button(L10n.string("Remove Marker"), role: .destructive) {
                    editor.cancelVoiceMarker()
                    onDraftChange(nil)
                    editor.deleteSelectedTimelineMarker()
                    onDismiss()
                }
                .buttonStyle(.capsule(.secondary, size: .small))
                Button(L10n.string("Resolve")) {
                    draft.status = .resolved
                    apply(actionName: "Resolve Marker")
                }
                .buttonStyle(.capsule(.secondary, size: .small))
                .help(L10n.string("Hide this marker from the timeline and keep it in the Markers list."))
                VoiceMarkerStatus(activity: editor.voiceMarkerActivity, markerId: marker.id)
                Spacer()
                Button(L10n.string("Done")) { apply() }
                    .buttonStyle(.capsule(.prominent, size: .small))
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(AppTheme.Spacing.md)
        .frame(width: AppTheme.TimelineMarker.editorWidth)
        .overlay { VoiceMarkerRecordingBorder(activity: editor.voiceMarkerActivity, markerId: marker.id) }
        .task { commentsFocused = true }
        .onChange(of: draft) { _, new in onDraftChange(new) }
        .onChange(of: editor.voiceMarkerActivity.completion) { _, completion in
            guard let completion, completion.markerId == draft.id else { return }
            editor.voiceMarkerActivity.completion = nil
            draft.applyVoiceNote(completion.text, color: VoiceMarkerSettings.color)
            onPreview(draft)
            guard VoiceMarkerSettings.keepsEditorOpen else {
                apply()
                return
            }
            commentsFocused = false
            onReturnFocus()
        }
        // Escape cancels: the marker keeps what it had before the editor opened.
        .onExitCommand {
            editor.cancelVoiceMarker()
            onDraftChange(nil)
            onDismiss()
        }
    }
    private func fieldLabel(_ label: String) -> some View {
        Text(label)
            .font(.system(size: AppTheme.FontSize.xs))
            .foregroundStyle(AppTheme.Text.tertiaryColor)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .frame(height: AppTheme.EditorPanel.fieldMinHeight)
    }
    private func timeField(_ keyPath: WritableKeyPath<TimelineMarker, Int>) -> some View {
        let update: (Double) -> Void = {
            draft[keyPath: keyPath] = Int($0)
            onPreview(draft)
        }
        return ScrubbableNumberField(
            value: Double(draft[keyPath: keyPath]),
            range: 0...Double(Int32.max),
            dragSensitivity: 1,
            fieldWidth: AppTheme.TimelineMarker.timeFieldWidth,
            fieldFill: AppTheme.Background.raisedColor,
            dragValueAdjustment: { $0.rounded() },
            displayTextOverride: { formatTimecode(frame: Int($0), fps: fps) },
            parseTextOverride: { parseTimecode($0, fps: fps).map(Double.init) },
            onChanged: update,
            onCommit: update
        )
    }
    private func apply(actionName: String = "Edit Marker") {
        do {
            _ = try editor.changeTimelineMarkers(
                updates: [draft],
                actionName: actionName
            )
            editor.selectedTimelineMarkerIds = []
            onDraftChange(nil)
            onDismiss()
        } catch {
            editor.refuseWithToast(L10n.string("Check the marker name, position, and duration."))
        }
    }
}

/// Pulses with the microphone level while this marker is being dictated.
private struct VoiceMarkerRecordingBorder: View {
    let activity: VoiceMarkerActivity
    let markerId: String

    var body: some View {
        let active = activity.markerId == markerId && activity.phase != .idle
        let level = CGFloat(activity.phase == .recording ? activity.level : 0)
        let theme = AppTheme.TimelineMarker.self
        RoundedRectangle(cornerRadius: AppTheme.Radius.mdLg)
            .strokeBorder(
                theme.voiceRecordingColor.opacity(active ? AppTheme.Opacity.opaque : AppTheme.Opacity.transparent),
                lineWidth: theme.voiceBorderMinWidth + (theme.voiceBorderMaxWidth - theme.voiceBorderMinWidth) * level
            )
            .shadow(
                color: theme.voiceRecordingColor.opacity(active ? AppTheme.Opacity.opaque : AppTheme.Opacity.transparent),
                radius: theme.voiceGlowMaxRadius * level
            )
            .animation(.easeOut(duration: AppTheme.Anim.voiceLevel), value: level)
            .animation(.easeOut(duration: AppTheme.Anim.transition), value: active)
            .allowsHitTesting(false)
    }
}

private struct VoiceMarkerStatus: View {
    let activity: VoiceMarkerActivity
    let markerId: String

    var body: some View {
        if activity.markerId == markerId {
            switch activity.phase {
            case .recording:
                HStack(spacing: AppTheme.Spacing.xs) {
                    Circle()
                        .fill(AppTheme.TimelineMarker.voiceRecordingColor)
                        .frame(width: AppTheme.Spacing.sm, height: AppTheme.Spacing.sm)
                    label(L10n.string("Listening…"))
                }
            case .transcribing:
                HStack(spacing: AppTheme.Spacing.xs) {
                    ProgressView().controlSize(.mini)
                    label(L10n.string("Transcribing…"))
                }
            case .idle:
                EmptyView()
            }
        }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.system(size: AppTheme.FontSize.xs))
            .foregroundStyle(AppTheme.Text.secondaryColor)
            .lineLimit(1)
    }
}
