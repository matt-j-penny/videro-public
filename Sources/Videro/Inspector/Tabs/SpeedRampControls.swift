import SwiftUI

/// Speed ramp: pick a shape, then adjust where each point sits along the clip and how fast it plays there.
struct SpeedRampControls: View {
    let clips: [Clip]
    @Environment(EditorViewModel.self) private var editor

    private var ids: [String] { clips.map(\.id) }
    private var curve: SpeedCurve? { sharedClipValue(clips) { $0.speedCurve } ?? nil }

    var body: some View {
        InspectorRow(label: L10n.string("Ramp"), onReset: { editor.commitSpeedCurve(ids: ids, curve: nil) }) {
            Menu {
                Button(L10n.string("Off")) { editor.commitSpeedCurve(ids: ids, curve: nil) }
                ForEach(SpeedCurve.Preset.allCases, id: \.self) { preset in
                    Button(L10n.string(key: preset.displayName)) {
                        editor.commitSpeedCurve(ids: ids, curve: preset.curve)
                    }
                }
            } label: {
                EditorMenuValue(text: label)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().focusable(false)
        }
        if let curve {
            ForEach(Array(curve.points.enumerated()), id: \.offset) { index, point in
                pointRow(index, point, in: curve)
            }
            Button(L10n.string("Add Point")) { addPoint(to: curve) }
                .buttonStyle(.capsule(.secondary))
        }
    }

    private var label: String {
        guard let curve else { return L10n.string("Off") }
        if let preset = SpeedCurve.Preset.allCases.first(where: { $0.curve == curve }) {
            return L10n.string(key: preset.displayName)
        }
        return L10n.string("Custom")
    }

    private func pointRow(_ index: Int, _ point: SpeedCurve.Point, in curve: SpeedCurve) -> some View {
        InspectorRow(
            label: L10n.string("Point \(index + 1)"),
            onReset: curve.points.count > 2 ? { remove(index, from: curve) } : nil
        ) {
            HStack(spacing: AppTheme.Spacing.sm) {
                ScrubbableNumberField(
                    value: point.position * 100,
                    range: 0...100,
                    format: "%.0f",
                    valueSuffix: "%",
                    dragSensitivity: 0.5,
                    fieldWidth: AppTheme.EditorPanel.numericFieldWidth,
                    onChanged: { _ in }
                ) { new in
                    set(index, in: curve) { $0.position = new / 100 }
                }
                ScrubbableNumberField(
                    value: point.factor,
                    range: SpeedCurve.factorRange,
                    format: "%.2f",
                    valueSuffix: "x",
                    dragSensitivity: 0.01,
                    fieldWidth: AppTheme.EditorPanel.numericFieldWidth,
                    onChanged: { _ in }
                ) { new in
                    set(index, in: curve) { $0.factor = new }
                }
            }
        }
    }

    private func set(_ index: Int, in curve: SpeedCurve, _ modify: (inout SpeedCurve.Point) -> Void) {
        var points = curve.points
        modify(&points[index])
        editor.commitSpeedCurve(ids: ids, curve: SpeedCurve(points: points))
    }

    private func remove(_ index: Int, from curve: SpeedCurve) {
        var points = curve.points
        points.remove(at: index)
        editor.commitSpeedCurve(ids: ids, curve: SpeedCurve(points: points))
    }

    /// Adds a point in the widest gap, at the speed the curve already has there.
    private func addPoint(to curve: SpeedCurve) {
        let stops = [0] + curve.points.map(\.position) + [1]
        guard let gap = zip(stops, stops.dropFirst()).max(by: { $0.1 - $0.0 < $1.1 - $1.0 }) else { return }
        let position = (gap.0 + gap.1) / 2
        let total = max(curve.multiplier(at: 0), .leastNonzeroMagnitude)
        let factor = curve.multiplier(at: position) / total * (curve.points.first?.factor ?? 1)
        editor.commitSpeedCurve(
            ids: ids,
            curve: SpeedCurve(points: curve.points + [.init(position: position, factor: factor)])
        )
    }
}
