import SwiftUI

struct TextTab: View {
    let clips: [Clip]
    @Environment(EditorViewModel.self) private var editor

    private static let defaults = TextStyle()

    private var clip: Clip { clips[0] }
    private var clipIds: [String] { clips.map(\.id) }
    private var isBatch: Bool { clips.count > 1 }

    private var fillMode: TextFillMode? {
        sharedClipValue(clips) { $0.textFillMode ?? .color }
    }

    private var styleDefaults: TextStyle {
        var defaults = Self.defaults
        if fillMode == .footage {
            defaults.color = TextFillMode.defaultFootageMatteColor
        }
        return defaults
    }

    private var showsColorControl: Bool {
        guard let fillMode else { return false }
        return fillMode != .inverted
    }

    private var showsSolidFillControls: Bool {
        fillMode == .color
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.zero) {
            contentField
            TextStyleControls(
                selection: TextStyleSelection(
                    styles: clips.map { $0.textStyle ?? styleDefaults },
                    fallback: styleDefaults
                ),
                defaults: styleDefaults,
                showsColorControl: showsColorControl,
                showsSolidFillControls: showsSolidFillControls,
                keyframeClips: clips,
                actions: styleActions,
                afterAlignment: {
                    positionSection
                    tiltSection
                    rotationSection
                    fillModeRow
                },
                afterColor: { opacitySlider }
            )
        }
    }

    private var fillModeRow: some View {
        let current = sharedClipValue(clips) { $0.textFillMode ?? .color }
        return InspectorRow(
            label: L10n.string("Fill"),
            onReset: {
                editor.commitClipProperties(clipIds: clipIds) { $0.setTextFillMode(.color) }
            }
        ) {
            Menu {
                ForEach(TextFillMode.allCases, id: \.self) { mode in
                    Button(L10n.string(key: mode.displayName)) {
                        editor.commitClipProperties(clipIds: clipIds) {
                            $0.setTextFillMode(mode)
                        }
                    }
                }
            } label: {
                EditorMenuValue(text: current.map { L10n.string(key: $0.displayName) } ?? "—")
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().focusable(false)
        }
    }

    private var contentField: some View {
        EditorPanelGroup(L10n.string("Text")) {
            TextContentField(
                text: Binding(
                    get: { clip.textContent ?? "" },
                    set: { new in
                        guard !isBatch else { return }
                        editor.applyTextContent(clipId: clip.id, content: new)
                    }
                ),
                onCommit: { new in
                    guard !isBatch else { return }
                    editor.commitTextContent(clipId: clip.id, content: new)
                }
            )
            .disabled(isBatch)
            .opacity(isBatch ? AppTheme.Opacity.medium : AppTheme.Opacity.opaque)
            .frame(minHeight: AppTheme.EditorPanel.textEditorMinHeight)
            .padding(AppTheme.Spacing.smMd)
            .editorValueField()
        }
    }

    private var opacitySlider: some View {
        InspectorRow(
            label: L10n.string("Opacity"),
            onReset: {
                editor.commitClipProperties(clipIds: clipIds) {
                    $0.opacity = 1
                    $0.opacityTrack = nil
                }
            }
        ) {
            KeyframePropertyValueFields(
                clips: clips,
                property: .opacity,
                style: .inspector
            )
        }
    }

    @ViewBuilder
    private var positionSection: some View {
        InspectorRow(
            label: L10n.string("Position"),
            onReset: {
                editor.commitClipProperties(clipIds: clipIds) {
                    $0.transform.centerX = Transform().centerX
                    $0.transform.centerY = Transform().centerY
                    $0.positionTrack = nil
                }
            }
        ) {
            KeyframePropertyValueFields(
                clips: clips,
                property: .position,
                style: .inspector
            )
        }
    }

    private var tiltSection: some View {
        InspectorRow(
            label: L10n.string("Tilt"),
            onReset: {
                editor.commitClipProperties(clipIds: clipIds, actionName: "Reset Text Tilt") {
                    $0.transform.rotationX = 0
                    $0.transform.rotationY = 0
                }
            }
        ) {
            HStack(spacing: AppTheme.Spacing.sm) {
                tiltField("X", keyPath: \.rotationX)
                tiltField("Y", keyPath: \.rotationY)
            }
            .fixedSize()
        }
    }

    private func tiltField(_ axis: String, keyPath: WritableKeyPath<Transform, Double>) -> some View {
        ScrubbableNumberField(
            value: sharedClipValue(clips) { $0.transform[keyPath: keyPath] },
            range: Transform.tiltRotationRange,
            format: "%.0f",
            valueSuffix: "°",
            fieldWidth: AppTheme.EditorPanel.compactNumericFieldWidth,
            trailingLabel: axis,
            onChanged: { value in
                editor.applyClipProperties(clipIds: clipIds) {
                    $0.transform[keyPath: keyPath] = value
                }
            }
        ) { value in
            editor.commitClipProperties(clipIds: clipIds, actionName: "Change Text Tilt") {
                $0.transform[keyPath: keyPath] = value
            }
        }
    }

    private var rotationSection: some View {
        InspectorRow(
            label: L10n.string("Rotation"),
            onReset: {
                editor.commitClipProperties(clipIds: clipIds, actionName: "Reset Rotation") {
                    $0.transform.rotation = Transform().rotation
                    $0.rotationTrack = nil
                }
            }
        ) {
            KeyframePropertyValueFields(
                clips: clips,
                property: .rotation,
                style: .inspector
            )
        }
    }

    private var styleActions: TextStyleEditingActions {
        TextStyleEditingActions(
            apply: { fitToContent, mutation in
                editor.applyTextStyles(
                    clipIds: clipIds,
                    fitToContent: fitToContent,
                    mutation
                )
            },
            commit: { fitToContent, mutation in
                editor.commitTextStyles(
                    clipIds: clipIds,
                    fitToContent: fitToContent,
                    mutation
                )
            },
            commitColor: { key, mutation in
                editor.debouncedCommitTextStyles(clipIds: clipIds, key: key, mutation)
            },
            cancelPending: { editor.cancelDebouncedCommit(key: $0) },
            cancelFontPreview: { _ in
                editor.revertClipProperties(clipIds: clipIds)
            }
        )
    }
}

struct TextAnimateTab: View {
    let clips: [Clip]
    @Environment(EditorViewModel.self) private var editor
    @State private var selectedWord: Int?

    private var clip: Clip { clips[0] }
    private var targetIds: [String] {
        editor.captionGroupTextClipIds(expanding: clips.map(\.id))
    }

    var body: some View {
        let anim = clip.textAnimation ?? TextAnimation()
        EditorPanelGroup(L10n.string("Animation")) {
            CaptionPresetGallery(
                selection: Binding(
                    get: { anim.preset },
                    set: { new in setAnim { $0.preset = new } }
                ),
                highlight: anim.highlight
            )
            menuRow(L10n.string("Effect"), value: anim.effect, onReset: { setAnim { $0.effect = .none } }) { new in
                setAnim { $0.effect = new }
            }
            if anim.effect != .none, anim.effect != .typewriter {
                menuRow(L10n.string("Arrives"), value: anim.delivery, onReset: { setAnim { $0.delivery = .clip } }) { new in
                    setAnim { $0.delivery = new }
                }
            }
            highlightModeRow(anim)
            if anim.highlight != nil { highlightRow(anim) }
        }
        if clips.count == 1 { wordStylesGroup }
    }

    private func setAnim(_ modify: (inout TextAnimation) -> Void) {
        var a = clip.textAnimation ?? TextAnimation()
        modify(&a)
        let value: TextAnimation? = a.isActive ? a : nil
        editor.cancelDebouncedCommit(key: "textHighlight")
        editor.commitClipProperties(clipIds: targetIds) { $0.textAnimation = value }
    }

    private func menuRow<Value: CaseIterable & Hashable>(
        _ label: String,
        value: Value,
        onReset: @escaping () -> Void,
        onSelect: @escaping (Value) -> Void
    ) -> some View where Value.AllCases: RandomAccessCollection, Value: AnimationOption {
        InspectorRow(label: label, onReset: onReset) {
            Menu {
                ForEach(Array(Value.allCases), id: \.self) { option in
                    Button(L10n.string(key: option.displayName)) { onSelect(option) }
                }
            } label: {
                EditorMenuValue(text: L10n.string(key: value.displayName))
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().focusable(false)
        }
    }

    private func highlightModeRow(_ anim: TextAnimation) -> some View {
        InspectorRow(label: L10n.string("Spoken Word"), onReset: { setAnim { $0.highlight = nil } }) {
            Menu {
                Button(L10n.string("Off")) { setAnim { $0.highlight = nil } }
                ForEach(TextAnimation.HighlightStyle.allCases, id: \.self) { style in
                    Button(L10n.string(key: style.displayName)) {
                        setAnim {
                            $0.highlight = $0.highlight ?? TextAnimation.defaultHighlight
                            $0.highlightStyle = style
                        }
                    }
                }
            } label: {
                EditorMenuValue(text: anim.highlight == nil
                    ? L10n.string("Off")
                    : L10n.string(key: anim.highlightStyle.displayName))
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().focusable(false)
        }
    }

    private func highlightRow(_ anim: TextAnimation) -> some View {
        InspectorRow(
            label: L10n.string("Highlight"),
            onReset: {
                editor.cancelDebouncedCommit(key: "textHighlight")
                editor.commitClipProperties(clipIds: targetIds) {
                    guard var animation = $0.textAnimation else { return }
                    animation.highlight = TextAnimation.defaultHighlight
                    $0.textAnimation = animation
                }
            }
        ) {
            ColorField(
                displayColor: (anim.highlight ?? TextAnimation.defaultHighlight).swiftUIColor,
                onUserChange: { new in
                    editor.debouncedCommitClipProperties(clipIds: targetIds, key: "textHighlight") {
                        guard var a = $0.textAnimation, a.highlight != nil else { return }
                        a.highlight = TextStyle.RGBA(new)
                        $0.textAnimation = a
                    }
                }
            )
        }
    }

    // MARK: - Word styles

    private var words: [String] {
        TextFrameRenderer.wordTokens(in: (clip.textStyle ?? TextStyle()).displayText(clip.textContent ?? ""))
    }

    private var wordStylesGroup: some View {
        let words = words
        let styles = clip.wordStyles ?? [:]
        let selected = selectedWord.flatMap { words.indices.contains($0) ? $0 : nil }
        return EditorPanelGroup(L10n.string("Word Styles")) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: AppTheme.Spacing.xs) {
                    ForEach(Array(words.enumerated()), id: \.offset) { index, word in
                        Button(word) { selectedWord = selected == index ? nil : index }
                            .buttonStyle(.capsule(selected == index ? .prominent : .secondary))
                            .foregroundStyle(styles[index]?.color?.swiftUIColor ?? AppTheme.Text.primaryColor)
                    }
                }
            }
            if let selected {
                let style = styles[selected] ?? WordStyle()
                InspectorRow(label: L10n.string("Color"), onReset: { setWordStyle(selected) { $0.color = nil } }) {
                    ColorField(
                        displayColor: (style.color ?? (clip.textStyle ?? TextStyle()).color).swiftUIColor,
                        onUserChange: { new in setWordStyle(selected, debounced: true) { $0.color = TextStyle.RGBA(new) } }
                    )
                }
                InspectorRow(label: L10n.string("Background"), onReset: { setWordStyle(selected) { $0.background = nil } }) {
                    ColorField(
                        displayColor: (style.background ?? TextStyle.RGBA(r: 0, g: 0, b: 0, a: 0)).swiftUIColor,
                        onUserChange: { new in setWordStyle(selected, debounced: true) { $0.background = TextStyle.RGBA(new) } }
                    )
                }
                InspectorRow(label: L10n.string("Opacity"), onReset: { setWordStyle(selected) { $0.opacity = nil } }) {
                    ScrubbableNumberField(
                        value: style.opacity ?? 1,
                        range: 0...1,
                        format: "%.2f",
                        dragSensitivity: 0.01,
                        fieldWidth: AppTheme.EditorPanel.numericFieldWidth,
                        onChanged: { new in setWordStyle(selected, debounced: true) { $0.opacity = new } }
                    ) { new in
                        setWordStyle(selected) { $0.opacity = new }
                    }
                }
            } else if !styles.isEmpty {
                Button(L10n.string("Clear All Word Styles")) {
                    editor.commitClipProperties(clipIds: [clip.id]) { $0.wordStyles = nil }
                }
                .buttonStyle(.capsule(.secondary))
            }
        }
    }

    private func setWordStyle(_ index: Int, debounced: Bool = false, _ modify: @escaping (inout WordStyle) -> Void) {
        let apply: (inout Clip) -> Void = { clip in
            var styles = clip.wordStyles ?? [:]
            var style = styles[index] ?? WordStyle()
            modify(&style)
            styles[index] = style.isEmpty ? nil : style
            clip.wordStyles = styles.isEmpty ? nil : styles
        }
        if debounced {
            editor.debouncedCommitClipProperties(clipIds: [clip.id], key: "wordStyle", apply)
        } else {
            editor.cancelDebouncedCommit(key: "wordStyle")
            editor.commitClipProperties(clipIds: [clip.id], apply)
        }
    }
}

/// A text animation choice shown in an inspector menu.
protocol AnimationOption {
    var displayName: String { get }
}

extension TextAnimation.Effect: AnimationOption {}
extension TextAnimation.Delivery: AnimationOption {}
