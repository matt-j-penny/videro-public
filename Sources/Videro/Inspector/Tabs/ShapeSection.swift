import SwiftUI

/// Look of the selected shape clips: kind, fill, stroke and corner radius.
struct ShapeSection: View {
    let clips: [Clip]
    @Environment(EditorViewModel.self) private var editor

    private static let defaultStrokeColor = TextStyle.RGBA(r: 0, g: 0, b: 0, a: 1)
    private static let defaultStrokeWidth = 4.0

    private var clipIds: [String] { clips.map(\.id) }
    private var shapes: [ClipShape] { clips.compactMap(\.shape) }
    private var primary: ClipShape { shapes.first ?? ClipShape() }

    private func shared<Value: Equatable>(_ keyPath: KeyPath<ClipShape, Value>) -> Value? {
        sharedClipValue(clips) { ($0.shape ?? ClipShape())[keyPath: keyPath] }
    }

    private var allowsStroke: Bool { shapes.allSatisfy { $0.kind != .line } }
    private var allowsCornerRadius: Bool { shapes.allSatisfy { $0.kind != .ellipse } }

    var body: some View {
        EditorPanelGroup(L10n.string("Shape")) {
            kindRow
            fillRow
            if allowsStroke {
                strokeRow
                if shared(\.drawsStroke) == true { strokeWidthRow }
            }
            if allowsCornerRadius { cornerRadiusRow }
        }
    }

    private func commit(_ actionName: String, _ modify: @escaping (inout ClipShape) -> Void) {
        editor.commitClipProperties(clipIds: clipIds, actionName: actionName) { $0.modifyShape(modify) }
    }

    private var kindRow: some View {
        InspectorRow(label: L10n.string("Kind")) {
            Menu {
                ForEach(ClipShape.Kind.allCases, id: \.self) { kind in
                    Button(L10n.string(key: kind.displayName)) {
                        commit("Change Shape") { $0.setKind(kind) }
                    }
                }
            } label: {
                EditorMenuValue(text: shared(\.kind).map { L10n.string(key: $0.displayName) } ?? "—")
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().focusable(false)
        }
    }

    private var fillRow: some View {
        colorRow(
            label: L10n.string("Fill"),
            keyPath: \.fillColor,
            fallback: ClipShape.defaultFillColor,
            debounceKey: "shapeFill",
            onEnable: { _ in }
        )
    }

    private var strokeRow: some View {
        colorRow(
            label: L10n.string("Stroke"),
            keyPath: \.strokeColor,
            fallback: Self.defaultStrokeColor,
            debounceKey: "shapeStroke",
            onEnable: { if $0.strokeWidth <= 0 { $0.strokeWidth = Self.defaultStrokeWidth } }
        )
    }

    private func colorRow(
        label: String,
        keyPath: WritableKeyPath<ClipShape, TextStyle.RGBA?>,
        fallback: TextStyle.RGBA,
        debounceKey: String,
        onEnable: @escaping (inout ClipShape) -> Void
    ) -> some View {
        let enabled = sharedClipValue(clips) { $0.shape?[keyPath: keyPath] != nil }
        return InspectorRow(label: label) {
            HStack(spacing: AppTheme.Spacing.sm) {
                if enabled == true {
                    ColorField(
                        displayColor: (primary[keyPath: keyPath] ?? fallback).swiftUIColor,
                        onUserChange: { color in
                            editor.debouncedCommitClipProperties(clipIds: clipIds, key: debounceKey) {
                                $0.modifyShape { $0[keyPath: keyPath] = TextStyle.RGBA(color) }
                            }
                        }
                    )
                }
                Toggle(
                    String(),
                    isOn: Binding(
                        get: { enabled ?? false },
                        set: { isOn in
                            editor.cancelDebouncedCommit(key: debounceKey)
                            commit("Change Shape") {
                                $0[keyPath: keyPath] = isOn ? ($0[keyPath: keyPath] ?? fallback) : nil
                                if isOn { onEnable(&$0) }
                            }
                        }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(AppTheme.Text.primaryColor.opacity(AppTheme.Opacity.strong))
                .accessibilityLabel(label)
            }
        }
    }

    private var strokeWidthRow: some View {
        InspectorRow(label: L10n.string("Stroke Width")) {
            ScrubbableNumberField(
                value: shared(\.strokeWidth),
                range: 1...ClipShape.maxStrokeWidth,
                onChanged: { value in
                    editor.applyClipProperties(clipIds: clipIds) { $0.modifyShape { $0.strokeWidth = value } }
                }
            ) { value in
                commit("Change Stroke Width") { $0.strokeWidth = value }
            }
        }
    }

    private var cornerRadiusRow: some View {
        InspectorRow(
            label: L10n.string("Corner Radius"),
            onReset: { commit("Change Corner Radius") { $0.cornerRadius = 0 } }
        ) {
            ScrubbableNumberField(
                value: shared(\.cornerRadius),
                range: 0...1,
                displayMultiplier: 100,
                valueSuffix: "%",
                dragSensitivity: 0.01,
                onChanged: { value in
                    editor.applyClipProperties(clipIds: clipIds) { $0.modifyShape { $0.cornerRadius = value } }
                }
            ) { value in
                commit("Change Corner Radius") { $0.cornerRadius = value }
            }
        }
    }
}
