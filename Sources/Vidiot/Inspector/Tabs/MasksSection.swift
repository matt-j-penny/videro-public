import SwiftUI

/// Add and edit the masks on one clip: shape, placement, softness, and the effects that apply inside it.
struct MasksSection: View {
    let clip: Clip
    @Environment(EditorViewModel.self) private var editor
    @State private var selectedMaskId: String?

    private var masks: [ClipMask] { clip.masks ?? [] }
    private var selected: ClipMask? {
        masks.first { $0.id == selectedMaskId } ?? masks.first
    }

    var body: some View {
        EditorPanelGroup(L10n.string("Masks")) {
            HStack(spacing: AppTheme.Spacing.xs) {
                ForEach(masks) { mask in
                    Button(mask.name.isEmpty ? L10n.string(key: mask.seed.type.displayName) : mask.name) {
                        selectedMaskId = mask.id
                    }
                    .buttonStyle(.capsule(selected?.id == mask.id ? .prominent : .secondary))
                    .opacity(mask.enabled ? AppTheme.Opacity.opaque : AppTheme.Opacity.medium)
                }
                Menu {
                    ForEach(ClipMask.Shape.allCases, id: \.self) { shape in
                        Button(L10n.string(key: shape.displayName)) { add(shape) }
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .menuStyle(.button).buttonStyle(.capsule(.secondary)).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(L10n.string("Add Mask"))
            }
            if let mask = selected {
                maskControls(mask)
            }
        }
    }

    @ViewBuilder
    private func maskControls(_ mask: ClipMask) -> some View {
        InspectorRow(label: L10n.string("Enabled")) {
            toggle(mask.enabled, label: L10n.string("Enabled")) { new in update(mask.id) { $0.enabled = new } }
        }
        InspectorRow(label: L10n.string("Invert")) {
            toggle(mask.inverted, label: L10n.string("Invert")) { new in update(mask.id) { $0.inverted = new } }
        }
        InspectorRow(label: L10n.string("Cut Out")) {
            toggle(mask.removesBackground, label: L10n.string("Cut Out")) { new in
                update(mask.id) { $0.removesBackground = new }
            }
        }
        number(L10n.string("X"), mask.seed.geometry.centerX, 0...1, 0.5, mask.id) { $0.seed.geometry.centerX = $1 }
        number(L10n.string("Y"), mask.seed.geometry.centerY, 0...1, 0.5, mask.id) { $0.seed.geometry.centerY = $1 }
        number(L10n.string("Width"), mask.seed.geometry.width, 0.01...2, 0.5, mask.id) { $0.seed.geometry.width = $1 }
        number(L10n.string("Height"), mask.seed.geometry.height, 0.01...2, 0.5, mask.id) { $0.seed.geometry.height = $1 }
        number(L10n.string("Rotation"), mask.seed.geometry.rotation, -180...180, 0, mask.id, format: "%.1f", sensitivity: 0.5) {
            $0.seed.geometry.rotation = $1
        }
        number(L10n.string("Feather"), mask.feather, ClipMask.featherRange, 0, mask.id, format: "%.0f", sensitivity: 1) {
            $0.feather = $1
        }
        number(L10n.string("Expand"), mask.expansion, ClipMask.expansionRange, 0, mask.id, format: "%.0f", sensitivity: 1) {
            $0.expansion = $1
        }

        ForEach(mask.effects) { effect in
            if let descriptor = EffectRegistry.descriptor(id: effect.type) {
                effectControls(effect, descriptor: descriptor, maskId: mask.id)
            }
        }

        HStack(spacing: AppTheme.Spacing.sm) {
            Menu(L10n.string("Add Effect")) {
                ForEach(Self.maskEffects) { descriptor in
                    Button(L10n.string(key: descriptor.displayName)) {
                        update(mask.id) { $0.effects.append(descriptor.makeEffect()) }
                    }
                }
            }
            .menuStyle(.button).buttonStyle(.capsule(.secondary)).fixedSize()
            Button(L10n.string("Delete Mask")) { remove(mask.id) }
                .buttonStyle(.capsule(.secondary))
        }
    }

    @ViewBuilder
    private func effectControls(_ effect: Effect, descriptor: EffectDescriptor, maskId: String) -> some View {
        InspectorRow(
            label: L10n.string(key: descriptor.displayName),
            onReset: { update(maskId) { $0.effects.removeAll { $0.id == effect.id } } }
        ) {
            toggle(effect.enabled, label: L10n.string(key: descriptor.displayName)) { new in
                update(maskId) { mask in
                    guard let i = mask.effects.firstIndex(where: { $0.id == effect.id }) else { return }
                    mask.effects[i].enabled = new
                }
            }
        }
        ForEach(descriptor.params, id: \.key) { spec in
            let span = spec.range.upperBound - spec.range.lowerBound
            number(
                L10n.string(key: spec.label),
                effect.params[spec.key]?.value ?? spec.defaultValue,
                spec.range, spec.defaultValue, maskId,
                format: span > 20 ? "%.0f" : "%.2f", sensitivity: span / 200
            ) { mask, new in
                guard let i = mask.effects.firstIndex(where: { $0.id == effect.id }) else { return }
                mask.effects[i].params[spec.key] = EffectParam(value: new)
            }
        }
    }

    /// Effects driven only by sliders; ones that need a file or a custom editor stay clip-level.
    private static let maskEffects: [EffectDescriptor] = EffectRegistry.all.filter {
        $0.resourceKey == nil && !$0.params.isEmpty
            && !["color.wheels", "color.hueCurves", "color.curves", "key.chroma"].contains($0.id)
    }

    // MARK: - Controls

    private func toggle(_ isOn: Bool, label: String, _ set: @escaping (Bool) -> Void) -> some View {
        Toggle(String(), isOn: Binding(get: { isOn }, set: set))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.mini)
            .accessibilityLabel(label)
    }

    private func number(
        _ label: String,
        _ value: Double,
        _ range: ClosedRange<Double>,
        _ resetValue: Double,
        _ maskId: String,
        format: String = "%.2f",
        sensitivity: Double = 0.005,
        _ set: @escaping (inout ClipMask, Double) -> Void
    ) -> some View {
        InspectorRow(label: label, onReset: { update(maskId) { set(&$0, resetValue) } }) {
            ScrubbableNumberField(
                value: value,
                range: range,
                format: format,
                dragSensitivity: sensitivity,
                fieldWidth: AppTheme.EditorPanel.numericFieldWidth,
                onChanged: { new in update(maskId, live: true) { set(&$0, new) } }
            ) { new in
                update(maskId) { set(&$0, new) }
            }
        }
    }

    // MARK: - Mutations

    private func add(_ shape: ClipMask.Shape) {
        let mask = ClipMask(shape: shape)
        selectedMaskId = mask.id
        editor.commitClipProperties(clipIds: [clip.id]) { $0.masks = ($0.masks ?? []) + [mask] }
    }

    private func remove(_ id: String) {
        selectedMaskId = nil
        editor.commitClipProperties(clipIds: [clip.id]) { clip in
            let kept = (clip.masks ?? []).filter { $0.id != id }
            clip.masks = kept.isEmpty ? nil : kept
        }
    }

    private func update(_ id: String, live: Bool = false, _ modify: @escaping (inout ClipMask) -> Void) {
        let apply: (inout Clip) -> Void = { clip in
            guard var masks = clip.masks, let i = masks.firstIndex(where: { $0.id == id }) else { return }
            modify(&masks[i])
            clip.masks = masks
        }
        if live {
            editor.debouncedCommitClipProperties(clipIds: [clip.id], key: "mask", apply)
        } else {
            editor.cancelDebouncedCommit(key: "mask")
            editor.commitClipProperties(clipIds: [clip.id], apply)
        }
    }
}
