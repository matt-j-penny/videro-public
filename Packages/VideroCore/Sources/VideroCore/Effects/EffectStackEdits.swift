import Foundation

/// The Adjust inspector's rows: which effect param each slider drives, grouped as the inspector shows them.
public struct AdjustControl: Codable, Sendable, Hashable {
    public let effectId: String
    public let paramKey: String
    public let label: String
}

public struct AdjustSubgroup: Codable, Sendable {
    public let title: String
    public let controls: [AdjustControl]
}

public enum AdjustLayout {
    private static func c(_ id: String, _ key: String, _ label: String) -> AdjustControl {
        AdjustControl(effectId: id, paramKey: key, label: label)
    }

    public static let tone = AdjustSubgroup(title: L10n.key("Tone"), controls: [
        c("color.exposure", "ev", L10n.key("Exposure")), c("color.contrast", "amount", L10n.key("Contrast")),
        c("color.highlightsShadows", "highlights", L10n.key("Highlights")), c("color.highlightsShadows", "shadows", L10n.key("Shadows")),
        c("color.blacksWhites", "blacks", L10n.key("Blacks")), c("color.blacksWhites", "whites", L10n.key("Whites")),
    ])
    public static let whiteBalance = AdjustSubgroup(title: L10n.key("White Balance"), controls: [
        c("color.temperature", "temperature", L10n.key("Temperature")), c("color.temperature", "tint", L10n.key("Tint")),
    ])
    public static let presence = AdjustSubgroup(title: L10n.key("Presence"), controls: [
        c("color.vibrance", "amount", L10n.key("Vibrance")), c("color.saturation", "amount", L10n.key("Saturation")),
    ])
    public static let detail = AdjustSubgroup(title: L10n.key("Detail"), controls: [
        c("blur.sharpen", "amount", L10n.key("Sharpen")), c("blur.noiseReduction", "amount", L10n.key("Noise Reduction")),
        c("detail.clarity", "clarity", L10n.key("Clarity")), c("detail.clarity", "dehaze", L10n.key("Dehaze")),
    ])
    public static let blur = AdjustSubgroup(title: L10n.key("Blur"), controls: [c("blur.gaussian", "radius", L10n.key("Blur"))])
    public static let motionBlur = AdjustSubgroup(title: L10n.key("Motion Blur"), controls: [
        c("blur.motion", "radius", L10n.key("Amount")), c("blur.motion", "angle", L10n.key("Angle")),
    ])
    public static let vignette = AdjustSubgroup(title: L10n.key("Vignette"), controls: [
        c("stylize.vignette", "amount", L10n.key("Amount")), c("stylize.vignette", "midpoint", L10n.key("Midpoint")),
        c("stylize.vignette", "roundness", L10n.key("Roundness")), c("stylize.vignette", "feather", L10n.key("Feather")),
    ])
    public static let grain = AdjustSubgroup(title: L10n.key("Film Grain"), controls: [
        c("stylize.grain", "amount", L10n.key("Amount")), c("stylize.grain", "size", L10n.key("Size")),
    ])
    public static let glow = AdjustSubgroup(title: L10n.key("Glow"), controls: [
        c("stylize.glow", "intensity", L10n.key("Intensity")), c("stylize.glow", "radius", L10n.key("Radius")),
        c("stylize.glow", "threshold", L10n.key("Threshold")), c("stylize.glow", "warmth", L10n.key("Warmth")),
    ])
    public static let chromaKey = AdjustSubgroup(title: L10n.key("Chroma Key"), controls: [
        c("key.chroma", "tolerance", L10n.key("Range")), c("key.chroma", "spill", L10n.key("Spill")),
    ])

    public static let basicSubgroups = [tone, whiteBalance, presence]
    public static let effectsSubgroups = [detail, blur, motionBlur, vignette, grain, glow, chromaKey]
    public static let basicEffectIds = Set(basicSubgroups.flatMap(\.controls).map(\.effectId))
    public static let effectsEffectIds = Set(effectsSubgroups.flatMap(\.controls).map(\.effectId)).union(["stylize.invert"])

    /// Effects a mask can scope: slider-only ones; file-backed and custom-editor effects stay clip-level.
    public static let maskEffects: [EffectSpec] = EffectCatalog.all.filter {
        $0.resourceKey == nil && !$0.params.isEmpty
            && !["color.wheels", "color.hueCurves", "color.curves", "key.chroma"].contains($0.id)
    }
}

public enum CurveChannel: String, Codable, Sendable, CaseIterable {
    case master, red, green, blue
}

/// Edits the Adjust inspector makes to a clip's effect stack. Each keeps one effect per type in canonical order
/// and drops an effect once it is back to neutral, so a neutral adjustment costs no render pass.
extension Array where Element == Effect {
    public mutating func upsertParam(effectId: String, key: String, value: Double) {
        guard let spec = EffectCatalog.spec(id: effectId) else { return }
        if let i = firstIndex(where: { $0.type == effectId }) {
            self[i].params[key] = EffectParam(value: value)
            let allDefault = spec.params.allSatisfy { p in (self[i].params[p.key]?.value ?? p.defaultValue) == p.defaultValue }
            if allDefault { remove(at: i) }
        } else {
            guard value != spec.params.first(where: { $0.key == key })?.defaultValue else { return }
            var effect = spec.makeEffect()
            effect.params[key] = EffectParam(value: value)
            insert(effect, at: Effect.insertIndex(self, for: effectId))
        }
    }

    public var gradeCurve: GradeCurve {
        first { $0.type == "color.curves" }?.params["curve"]?.string.flatMap(GradeCurve.init(json:)) ?? GradeCurve()
    }

    public mutating func setCurve(_ channel: CurveChannel, points: [CurvePoint]) {
        var curve = gradeCurve
        switch channel {
        case .master: curve.master = points
        case .red: curve.red = points
        case .green: curve.green = points
        case .blue: curve.blue = points
        }
        let existing = firstIndex { $0.type == "color.curves" }
        guard !curve.isIdentity, let json = curve.encoded() else {
            if let existing { remove(at: existing) }
            return
        }
        if let existing {
            self[existing].params["curve"] = EffectParam(string: json)
        } else {
            var effect = Effect(type: "color.curves")
            effect.params["curve"] = EffectParam(string: json)
            insert(effect, at: Effect.insertIndex(self, for: "color.curves"))
        }
    }

    public mutating func setHueCurve(_ channel: HueCurves.Channel, points: [CurvePoint]) {
        var curves = HueCurves.read(from: self)
        curves.set(channel, points)
        curves.upsert(into: &self)
    }

    public var lutPath: String? { first { $0.type == "color.lut" }?.params["path"]?.string }

    public mutating func setLUT(path: String) {
        if let i = firstIndex(where: { $0.type == "color.lut" }) {
            self[i].params["path"] = EffectParam(string: path)
        } else {
            var effect = Effect(type: "color.lut")
            effect.params["path"] = EffectParam(string: path)
            insert(effect, at: Effect.insertIndex(self, for: "color.lut"))
        }
    }

    public mutating func setLUTIntensity(_ value: Double) {
        guard let i = firstIndex(where: { $0.type == "color.lut" }) else { return }
        self[i].params["intensity"] = EffectParam(value: value)
    }

    public mutating func setInvert(_ applied: Bool) {
        if applied {
            if let i = firstIndex(where: { $0.type == "stylize.invert" }) {
                self[i].enabled = true
            } else if let spec = EffectCatalog.spec(id: "stylize.invert") {
                insert(spec.makeEffect(), at: Effect.insertIndex(self, for: "stylize.invert"))
            }
        } else {
            removeAll { $0.type == "stylize.invert" }
        }
    }

    public mutating func setEnabled(_ effectIds: Set<String>, _ enabled: Bool) {
        for i in indices where effectIds.contains(self[i].type) { self[i].enabled = enabled }
    }
}

/// Whether an Adjust section has effects on the clips and renders them.
public struct AdjustSectionState: Sendable, Equatable {
    public let hasEffects: Bool
    public let isEnabled: Bool

    public init(effectIds: Set<String>, clips: [Clip], chromaKeySamplingClipId: String? = nil) {
        var hasEffects = false
        var hasEnabledEffect = false
        for clip in clips {
            for effect in clip.effects ?? [] where effectIds.contains(effect.type) {
                hasEffects = true
                hasEnabledEffect = hasEnabledEffect || effect.enabled
            }
        }
        self.hasEffects = hasEffects
        let isSamplingChromaKey = effectIds.contains("key.chroma") && clips.contains { $0.id == chromaKeySamplingClipId }
        isEnabled = !hasEffects || hasEnabledEffect || isSamplingChromaKey
    }
}

extension Clip {
    /// Sets the crop shown at `frame`: a keyframe there when the crop is animated, otherwise the static crop.
    public mutating func writeCrop(_ newCrop: Crop, at frame: Int) {
        if cropTrack?.isActive == true {
            guard contains(timelineFrame: frame) else { return }
            upsertKeyframe(in: \.cropTrack, frame: frame, value: newCrop)
        } else {
            crop = newCrop
        }
    }
}
