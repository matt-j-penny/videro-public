import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension InspectorView {

    // MARK: - Effects Tab

    struct EffectControl: Hashable {
        let effectId: String
        let paramKey: String
        var label: String? = nil
        var gradient: [Color]? = nil
    }

    private func controls(_ group: AdjustSubgroup) -> [EffectControl] {
        group.controls.map { control in
            let gradient: [Color]? = switch (control.effectId, control.paramKey) {
            case ("color.temperature", "temperature"): AppTheme.Slider.tempGradient
            case ("color.temperature", "tint"): AppTheme.Slider.tintGradient
            default: nil
            }
            return EffectControl(effectId: control.effectId, paramKey: control.paramKey, label: control.label, gradient: gradient)
        }
    }

    private var basicEffectIds: Set<String> { AdjustLayout.basicEffectIds }

    private var effectsEffectIds: Set<String> { AdjustLayout.effectsEffectIds }

    @ViewBuilder
    func effectsTabContent(clips: [Clip]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            adjustSection(title: L10n.string("Basic Correction"), effectIds: basicEffectIds, clips: clips) {
                ForEach(AdjustLayout.basicSubgroups, id: \.title) { group in
                    adjustSubgroup(title: group.title, controls: controls(group), clips: clips)
                }
            }
            adjustSection(title: L10n.string("Curves"), effectIds: ["color.curves"], clips: clips) {
                curvesContent(clips: clips)
            }
            adjustSection(title: L10n.string("Color Wheels"), effectIds: ["color.wheels"], clips: clips) {
                wheelsContent(clips: clips)
            }
            adjustSection(title: L10n.string("Hue Curves"), effectIds: ["color.hueCurves"], clips: clips) {
                hueCurvesContent(clips: clips)
            }
            adjustSection(title: L10n.string("LUTs"), effectIds: ["color.lut"], clips: clips) {
                lutContent(clips: clips)
            }
            adjustSection(title: L10n.string("Effects"), effectIds: effectsEffectIds, clips: clips) {
                ForEach(AdjustLayout.effectsSubgroups, id: \.title) { group in
                    adjustSubgroup(title: group.title, controls: controls(group), clips: clips)
                }
                adjustToggleRow(
                    title: L10n.string("Invert Colors"),
                    isOn: Binding(
                        get: { invertApplied(to: clips) },
                        set: { setInvertApplied($0, clips: clips) }
                    )
                )
            }
        }
    }

    // MARK: Section chrome

    private var adjustSectionChildLabelInset: CGFloat { AppTheme.IconSize.xs }

    private var adjustSubgroupInset: CGFloat { AppTheme.Spacing.smMd }

    private var adjustSubgroupChildLabelInset: CGFloat {
        adjustSubgroupInset + AppTheme.IconSize.xxs + AppTheme.Spacing.xs
    }

    @ViewBuilder
    private func adjustSection<Content: View>(
        title: String,
        effectIds: Set<String>,
        clips: [Clip],
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        let state = adjustSectionState(effectIds, clips: clips)
        EditorPanelGroup(
            title,
            isExpanded: adjustSectionExpandedBinding(title),
            contentSpacing: AppTheme.Spacing.md,
            contentInsets: EdgeInsets(
                top: AppTheme.Spacing.md,
                leading: AppTheme.Spacing.lg,
                bottom: AppTheme.Spacing.md,
                trailing: AppTheme.Spacing.lg
            ),
            headerAccessory: {
                if state.hasEffects {
                    EditorResetButton(
                        title: title,
                        action: { resetEffects(effectIds, clips: clips, actionName: "Reset \(title)") }
                    )
                }
                Toggle(String(), isOn: Binding(
                    get: { state.isEnabled },
                    set: { setSectionEnabled(effectIds, clips: clips, enabled: $0) }
                ))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(!state.hasEffects)
                .help(state.hasEffects
                    ? L10n.string("Enable: \(title)")
                    : L10n.string("No adjustments yet"))
                .accessibilityLabel(L10n.string("Enable: \(title)"))
            }
        ) {
            Group {
                content()
            }
            .disabled(!state.isEnabled)
            .opacity(state.isEnabled ? AppTheme.Opacity.opaque : AppTheme.Opacity.medium)
        }
    }

    private func adjustSectionExpandedBinding(_ title: String) -> Binding<Bool> {
        Binding(
            get: { !collapsedAdjustSections.contains(title) },
            set: { expanded in
                if expanded {
                    collapsedAdjustSections.remove(title)
                } else {
                    collapsedAdjustSections.insert(title)
                }
            }
        )
    }

    @ViewBuilder
    private func adjustSubgroup(title: String, controls: [EffectControl], clips: [Clip]) -> some View {
        let expanded = !collapsedAdjustSubgroups.contains(title)
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            HStack(spacing: AppTheme.Spacing.xs) {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: AppTheme.FontSize.xxs))
                    .foregroundStyle(AppTheme.Text.mutedColor)
                    .frame(width: AppTheme.IconSize.xxs, alignment: .center)
                adjustSubgroupTitleLabel(title: title)
                Spacer(minLength: 0)
                if title == "Chroma Key", clips.count == 1, let clip = clips.first {
                    let sampling = editor.chromaKeySamplingClipId == clip.id
                    Button { editor.toggleChromaKeySampling(clipId: clip.id) } label: {
                        Image(systemName: "eyedropper")
                            .foregroundStyle(sampling ? AppTheme.Accent.primary : AppTheme.Text.secondaryColor)
                    }
                    .buttonStyle(.plain)
                    .disabled(editor.activePreviewTab != .timeline)
                    .help(sampling
                        ? L10n.string("Cancel key color sampling")
                        : L10n.string("Sample key color"))
                    .accessibilityLabel(sampling
                        ? L10n.string("Cancel Key Color Sampling")
                        : L10n.string("Sample Key Color"))
                }
            }
            .padding(.leading, adjustSubgroupInset)
            .contentShape(Rectangle())
            .onTapGesture {
                if expanded { collapsedAdjustSubgroups.insert(title) }
                else { collapsedAdjustSubgroups.remove(title) }
            }
            if expanded {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    ForEach(controls, id: \.self) { control in
                        adjustmentRow(control, clips: clips)
                    }
                }
            }
        }
    }

    private func adjustSubgroupTitleLabel(title: String) -> some View {
        Text(L10n.string(key: title))
            .font(.system(size: AppTheme.FontSize.sm, weight: AppTheme.FontWeight.medium))
            .foregroundStyle(AppTheme.Text.secondaryColor)
            .fixedSize()
    }

    private func adjustRowLabel(_ title: String, inset: CGFloat) -> some View {
        Text(L10n.string(key: title))
            .font(.system(size: AppTheme.FontSize.sm))
            .foregroundStyle(AppTheme.Text.secondaryColor)
            .lineLimit(1)
            .padding(.leading, inset)
            .frame(width: AppTheme.Slider.labelColumn, alignment: .leading)
    }

    private func adjustToggleRow(title: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            Color.clear
                .frame(width: AppTheme.IconSize.xxs, height: AppTheme.IconSize.xxs)
            adjustSubgroupTitleLabel(title: title)
            Spacer(minLength: 0)
            Toggle(String(), isOn: isOn)
                .toggleStyle(.checkbox)
                .labelsHidden()
                .accessibilityLabel(L10n.string(key: title))
        }
        .padding(.leading, adjustSubgroupInset)
    }

    private func invertApplied(to clips: [Clip]) -> Bool {
        !clips.isEmpty && clips.allSatisfy { clip in
            (clip.effects ?? []).contains { $0.type == "stylize.invert" && $0.enabled }
        }
    }

    private func setInvertApplied(_ applied: Bool, clips: [Clip]) {
        let currentClips = clips.compactMap { editor.clipFor(id: $0.id) }
        guard !applied || (
            currentClips.count == clips.count
                && sectionEnabled(effectsEffectIds, clips: currentClips)
        ) else { return }
        commitEffects(
            clips,
            actionName: applied ? "Apply Invert Colors" : "Remove Invert Colors"
        ) { $0.setInvert(applied) }
    }

    // MARK: Curves

    @ViewBuilder
    private func curvesContent(clips: [Clip]) -> some View {
        CurveEditorView(
            curve: curve(in: clips.first?.effects ?? []),
            onChange: { setCurveChannel($0, points: $1, clips: clips, commit: false, action: "Edit Curves") },
            onCommit: { setCurveChannel($0, points: $1, clips: clips, commit: true, action: "Edit Curves") }
        )
    }

    private func curve(in effects: [Effect]) -> GradeCurve { effects.gradeCurve }

    private func setCurveChannel(
        _ channel: CurveEditorView.Channel,
        points: [CurvePoint],
        clips: [Clip],
        commit: Bool,
        action: String
    ) {
        let coreChannel: CurveChannel = switch channel {
        case .master: .master
        case .red: .red
        case .green: .green
        case .blue: .blue
        }
        let mutate: (inout [Effect]) -> Void = { $0.setCurve(coreChannel, points: points) }
        if commit {
            commitEffects(clips, actionName: action, mutate)
        } else {
            applyEffects(clips, mutate)
        }
    }

    // MARK: Hue curves

    @ViewBuilder
    private func hueCurvesContent(clips: [Clip]) -> some View {
        HueCurveEditorView(
            curves: HueCurves.read(from: clips.first?.effects ?? []),
            onChange: { setHueCurveChannel($0, points: $1, clips: clips, commit: false, action: "Edit Hue Curves") },
            onCommit: { setHueCurveChannel($0, points: $1, clips: clips, commit: true, action: "Edit Hue Curves") }
        )
    }

    private func setHueCurveChannel(
        _ channel: HueCurves.Channel,
        points: [CurvePoint],
        clips: [Clip],
        commit: Bool,
        action: String
    ) {
        let mutate: (inout [Effect]) -> Void = { $0.setHueCurve(channel, points: points) }
        if commit {
            commitEffects(clips, actionName: action, mutate)
        } else {
            applyEffects(clips, mutate)
        }
    }

    // MARK: Color wheels

    @ViewBuilder
    private func wheelsContent(clips: [Clip]) -> some View {
        HStack(alignment: .top, spacing: AppTheme.Spacing.md) {
            wheelControl(L10n.string("Lift"), prefix: "lift", clips: clips)
            wheelControl(L10n.string("Gamma"), prefix: "gamma", clips: clips)
            wheelControl(L10n.string("Gain"), prefix: "gain", clips: clips)
        }
        .frame(maxWidth: .infinity)
    }

    private func wheelControl(_ title: String, prefix: String, clips: [Clip]) -> some View {
        let mKey = "\(prefix)_m"
        let mSpec = EffectRegistry.descriptor(id: "color.wheels")?.params.first { $0.key == mKey }
        let mDefault = mSpec?.defaultValue ?? 0
        let mRange = mSpec?.range ?? 0...2
        return ColorWheelControl(
            title: title,
            x: sharedClipValue(clips) { wheelParam($0, "\(prefix)_x", default: 0) } ?? 0,
            y: sharedClipValue(clips) { wheelParam($0, "\(prefix)_y", default: 0) } ?? 0,
            master: sharedClipValue(clips) { wheelParam($0, mKey, default: mDefault) } ?? mDefault,
            masterRange: mRange,
            masterDefault: mDefault,
            onColorChanged: { setWheelColor(prefix, $0, $1, clips: clips, commit: false) },
            onColorCommit: { setWheelColor(prefix, $0, $1, clips: clips, commit: true) },
            onMasterChanged: { setControlParam(EffectControl(effectId: "color.wheels", paramKey: mKey), label: title, value: $0, clips: clips, commit: false) },
            onMasterCommit: { setControlParam(EffectControl(effectId: "color.wheels", paramKey: mKey), label: title, value: $0, clips: clips, commit: true) }
        )
    }

    private func wheelParam(_ clip: Clip, _ key: String, default def: Double) -> Double {
        (clip.effects ?? []).first { $0.type == "color.wheels" }?.params[key]?.resolved(at: 0, default: def) ?? def
    }

    /// Both pad axes upserted in one mutation so a drag is a single undo entry.
    private func setWheelColor(_ prefix: String, _ x: Double, _ y: Double, clips: [Clip], commit: Bool) {
        let xc = EffectControl(effectId: "color.wheels", paramKey: "\(prefix)_x")
        let yc = EffectControl(effectId: "color.wheels", paramKey: "\(prefix)_y")
        let mutate: (inout [Effect]) -> Void = { effects in
            effects.upsertParam(effectId: xc.effectId, key: xc.paramKey, value: x)
            effects.upsertParam(effectId: yc.effectId, key: yc.paramKey, value: y)
        }
        if commit {
            commitEffects(clips, actionName: "Adjust \(prefix.capitalized)", mutate)
        } else {
            applyEffects(clips, mutate)
        }
    }

    // MARK: LUT

    @ViewBuilder
    private func lutContent(clips: [Clip]) -> some View {
        let path = lutPath(in: clips)
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            lutFileRow(path: path, clips: clips)
            if path != nil { lutIntensityRow(clips: clips) }
        }
    }

    private func lutFileRow(path: String?, clips: [Clip]) -> some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            adjustRowLabel(L10n.string("File"), inset: adjustSectionChildLabelInset)
            Button { chooseLUT(clips: clips) } label: {
                HStack(spacing: AppTheme.Spacing.xs) {
                    Image(systemName: "square.stack.3d.up")
                        .font(.system(size: AppTheme.FontSize.xs))
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                    Text(verbatim: path.map { ($0 as NSString).lastPathComponent } ?? L10n.string("Choose…"))
                        .font(.system(size: AppTheme.FontSize.sm))
                        .foregroundStyle(path == nil ? AppTheme.Text.tertiaryColor : AppTheme.Text.primaryColor)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, AppTheme.Spacing.smMd)
                .padding(.vertical, AppTheme.Spacing.xs)
                .frame(maxWidth: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                        .fill(AppTheme.Interaction.fill(AppTheme.Opacity.hint))
                )
            }
            .buttonStyle(.plain)
            .help(path ?? L10n.string("Choose a .cube LUT file"))
        }
        .frame(height: AppTheme.EditorPanel.fieldMinHeight)
    }

    private func lutIntensityRow(clips: [Clip]) -> some View {
        let spec = EffectRegistry.descriptor(id: "color.lut")?.params.first { $0.key == "intensity" }
        let range = spec?.range ?? 0...1
        let value = lutIntensity(in: clips)
        return HStack(spacing: AppTheme.Spacing.sm) {
            adjustRowLabel(L10n.string("Intensity"), inset: adjustSectionChildLabelInset)
            AdjustSlider(
                value: value, range: range, defaultValue: spec?.defaultValue ?? 1,
                onChanged: { setLUTIntensity($0, clips: clips, commit: false) },
                onCommit: { setLUTIntensity($0, clips: clips, commit: true) }
            )
            ScrubbableNumberField(
                value: value, range: range, displayMultiplier: 100, format: "%.0f",
                valueSuffix: "%", dragSensitivity: 0.5, fieldWidth: AppTheme.EditorPanel.numericFieldWidth,
                onChanged: { setLUTIntensity($0 / 100, clips: clips, commit: false) }
            ) { setLUTIntensity($0 / 100, clips: clips, commit: true) }
        }
        .frame(height: AppTheme.EditorPanel.fieldMinHeight)
    }

    private func lutPath(in clips: [Clip]) -> String? {
        (clips.first?.effects ?? []).lutPath
    }

    private func lutIntensity(in clips: [Clip]) -> Double {
        (clips.first?.effects ?? []).first { $0.type == "color.lut" }?
            .params["intensity"]?.resolved(at: 0, default: 1) ?? 1
    }

    private func chooseLUT(clips: [Clip]) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = L10n.string("Choose a .cube LUT file")
        if let cube = UTType(filenameExtension: "cube") { panel.allowedContentTypes = [cube] }
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            setLUTPath(url.path, clips: clips)
        }
    }

    private func setLUTPath(_ path: String, clips: [Clip]) {
        // Copy into project storage so the LUT survives saves/moves (project packages drop unknown files).
        guard let stored = try? LUTLoader.store(path: path, projectId: editor.projectId) else { return }
        commitEffects(clips, actionName: "Apply LUT") { $0.setLUT(path: stored) }
    }

    private func setLUTIntensity(_ value: Double, clips: [Clip], commit: Bool) {
        let mutate: (inout [Effect]) -> Void = { $0.setLUTIntensity(value) }
        if commit {
            commitEffects(clips, actionName: "Change LUT Intensity", mutate)
        } else {
            applyEffects(clips, mutate)
        }
    }

    // MARK: Adjustment rows

    @ViewBuilder
    private func adjustmentRow(_ control: EffectControl, clips: [Clip]) -> some View {
        if let descriptor = EffectRegistry.descriptor(id: control.effectId),
           let spec = descriptor.params.first(where: { $0.key == control.paramKey }) {
            let label = control.label ?? spec.label
            HStack(spacing: AppTheme.Spacing.sm) {
                adjustRowLabel(label, inset: adjustSubgroupChildLabelInset)
                if control.effectId == Effect.gaussianBlurType,
                   control.paramKey == Effect.gaussianBlurRadiusKey {
                    Spacer(minLength: 0)
                    KeyframePropertyValueFields(clips: clips, property: .blur, style: .inspector)
                } else {
                    AdjustSlider(
                        value: sharedClipValue(clips) { controlValue($0, control, spec) } ?? spec.defaultValue,
                        range: spec.range,
                        gradient: control.gradient,
                        defaultValue: spec.defaultValue,
                        onChanged: { setControlParam(control, label: label, value: $0, clips: clips, commit: false) },
                        onCommit: { setControlParam(control, label: label, value: $0, clips: clips, commit: true) }
                    )
                    ScrubbableNumberField(
                        value: sharedClipValue(clips) { controlValue($0, control, spec) },
                        range: spec.range,
                        format: effectParamFormat(spec),
                        valueSuffix: spec.unit.isEmpty ? "" : " \(spec.unit)",
                        dragSensitivity: effectParamSensitivity(spec),
                        fieldWidth: AppTheme.EditorPanel.numericFieldWidth,
                        onChanged: { setControlParam(control, label: label, value: $0, clips: clips, commit: false) }
                    ) { setControlParam(control, label: label, value: $0, clips: clips, commit: true) }
                }
            }
            .frame(height: AppTheme.EditorPanel.fieldMinHeight)
        }
    }

    private func controlValue(_ clip: Clip, _ control: EffectControl, _ spec: EffectParamSpec) -> Double {
        (clip.effects ?? []).first { $0.type == control.effectId }?
            .params[control.paramKey]?.resolved(at: 0, default: spec.defaultValue) ?? spec.defaultValue
    }

    private func setControlParam(
        _ control: EffectControl, label: String, value: Double, clips: [Clip], commit: Bool
    ) {
        let mutate: (inout [Effect]) -> Void = { $0.upsertParam(effectId: control.effectId, key: control.paramKey, value: value) }
        if commit {
            commitEffects(clips, actionName: "Change \(label)", mutate)
        } else {
            applyEffects(clips, mutate)
        }
    }

    private func resetEffects(_ ids: Set<String>, clips: [Clip], actionName: String) {
        commitEffects(clips, actionName: actionName) { effects in
            effects.removeAll { ids.contains($0.type) }
        }
    }

    private func sectionEnabled(_ ids: Set<String>, clips: [Clip]) -> Bool {
        adjustSectionState(ids, clips: clips).isEnabled
    }

    private func adjustSectionState(_ ids: Set<String>, clips: [Clip]) -> AdjustSectionState {
        AdjustSectionState(
            effectIds: ids,
            clips: clips,
            chromaKeySamplingClipId: editor.chromaKeySamplingClipId
        )
    }

    private func setSectionEnabled(_ ids: Set<String>, clips: [Clip], enabled: Bool) {
        commitEffects(clips, actionName: enabled ? "Enable Section" : "Disable Section") { $0.setEnabled(ids, enabled) }
    }

    private func effectParamFormat(_ spec: EffectParamSpec) -> String {
        (spec.range.upperBound - spec.range.lowerBound) <= 20 ? "%.2f" : "%.0f"
    }

    private func effectParamSensitivity(_ spec: EffectParamSpec) -> Double {
        max(0.01, (spec.range.upperBound - spec.range.lowerBound) / 200)
    }

    /// Live edit (no undo entry) — mirrors applyClipProperty's refresh-only path.
    private func applyEffects(_ clips: [Clip], _ mutate: @escaping (inout [Effect]) -> Void) {
        editor.applyClipProperties(clipIds: clips.map(\.id)) { c in
            var effects = c.effects ?? []
            mutate(&effects)
            c.effects = effects.isEmpty ? nil : effects
        }
    }

    /// One undoable entry across all selected clips.
    private func commitEffects(
        _ clips: [Clip], actionName: String, _ mutate: @escaping (inout [Effect]) -> Void
    ) {
        editor.commitClipProperties(clipIds: clips.map(\.id), actionName: actionName) { c in
            var effects = c.effects ?? []
            mutate(&effects)
            c.effects = effects.isEmpty ? nil : effects
        }
    }
}
