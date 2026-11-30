import Foundation

public struct EffectParamSpec: Sendable, Equatable {
    public let key: String
    public let label: String
    public let range: ClosedRange<Double>
    public let defaultValue: Double
    public let unit: String

    public init(key: String, label: String, range: ClosedRange<Double>, defaultValue: Double, unit: String) {
        self.key = key
        self.label = label
        self.range = range
        self.defaultValue = defaultValue
        self.unit = unit
    }
}

/// What an effect type is and which parameters it takes; renderers on each platform key off `id`.
public struct EffectSpec: Identifiable, Sendable {
    public let id: String
    public let displayName: String
    public let category: String
    public let params: [EffectParamSpec]
    /// Applied in linear light: the renderer converts sRGB-encoded values to linear and back around it.
    public let linearizes: Bool
    /// The string param naming the effect's file resource (a LUT's path).
    public let resourceKey: String?

    init(id: String, displayName: String, category: String, params: [EffectParamSpec],
         linearizes: Bool = false, resourceKey: String? = nil) {
        self.id = id
        self.displayName = displayName
        self.category = category
        self.params = params
        self.linearizes = linearizes
        self.resourceKey = resourceKey
    }

    /// Default Effect instance for "Add Effect".
    public func makeEffect() -> Effect {
        Effect(type: id, params: params.reduce(into: [:]) { $0[$1.key] = EffectParam(value: $1.defaultValue) })
    }

    /// Every numeric param at a clip-relative frame, keyframes evaluated and clamped to its range.
    public func resolvedValues(_ effect: Effect, atOffset offset: Int) -> [String: Double] {
        var values: [String: Double] = [:]
        for spec in params {
            let raw = effect.params[spec.key]?.resolved(at: offset, default: spec.defaultValue) ?? spec.defaultValue
            values[spec.key] = min(spec.range.upperBound, max(spec.range.lowerBound, raw))
        }
        return values
    }
}

public enum EffectCatalog {
    private static func p(_ key: String, _ label: String, _ range: ClosedRange<Double>, _ value: Double, _ unit: String = "") -> EffectParamSpec {
        EffectParamSpec(key: key, label: label, range: range, defaultValue: value, unit: unit)
    }

    public static let all: [EffectSpec] = [
        EffectSpec(id: "color.exposure", displayName: "Exposure", category: "Color",
                   params: [p("ev", "Exposure", -3...3, 0)], linearizes: true),
        EffectSpec(id: "color.contrast", displayName: "Contrast", category: "Color",
                   params: [p("amount", "Contrast", 0.5...1.5, 1)]),
        EffectSpec(id: "color.saturation", displayName: "Saturation", category: "Color",
                   params: [p("amount", "Saturation", 0...2, 1)]),
        EffectSpec(id: "color.temperature", displayName: "Temperature & Tint", category: "Color",
                   params: [p("temperature", "Temperature", 2000...11000, 6500, "K"), p("tint", "Tint", -100...100, 0)]),
        EffectSpec(id: "color.highlightsShadows", displayName: "Highlights & Shadows", category: "Color",
                   params: [p("highlights", "Highlights", -1...1, 0), p("shadows", "Shadows", -1...1, 0)]),
        EffectSpec(id: "color.blacksWhites", displayName: "Levels", category: "Color",
                   params: [p("blacks", "Blacks", -1...1, 0), p("whites", "Whites", -1...1, 0)]),
        EffectSpec(id: "color.vibrance", displayName: "Vibrance", category: "Color",
                   params: [p("amount", "Vibrance", -1...1, 0)]),
        EffectSpec(id: "color.wheels", displayName: "Color Wheels", category: "Color", params: [
            p("lift_x", "Lift", -1...1, 0), p("lift_y", "Lift", -1...1, 0), p("lift_m", "Lift", -0.5...0.5, 0),
            p("gamma_x", "Gamma", -1...1, 0), p("gamma_y", "Gamma", -1...1, 0), p("gamma_m", "Gamma", 0.5...2, 1),
            p("gain_x", "Gain", -1...1, 0), p("gain_y", "Gain", -1...1, 0), p("gain_m", "Gain", 0.5...1.5, 1),
        ]),
        EffectSpec(id: "color.hueCurves", displayName: "Hue Curves", category: "Color", params: []),
        EffectSpec(id: "color.lut", displayName: "LUT", category: "Color",
                   params: [p("intensity", "Intensity", 0...1, 1)], resourceKey: "path"),
        EffectSpec(id: "color.curves", displayName: "Curves", category: "Color", params: []),
        EffectSpec(id: "detail.clarity", displayName: "Clarity & Haze", category: "Detail",
                   params: [p("clarity", "Clarity", -1...1, 0), p("dehaze", "Dehaze", -1...1, 0)]),
        EffectSpec(id: "blur.gaussian", displayName: "Gaussian Blur", category: "Blur & Sharpen",
                   params: [p("radius", "Radius", 0...100, 8, "px")]),
        EffectSpec(id: "blur.sharpen", displayName: "Sharpen", category: "Blur & Sharpen",
                   params: [p("amount", "Sharpness", 0...2, 0.4)]),
        EffectSpec(id: "blur.noiseReduction", displayName: "Noise Reduction", category: "Blur & Sharpen",
                   params: [p("amount", "Noise Reduction", 0...1, 0)]),
        EffectSpec(id: "blur.motion", displayName: "Motion Blur", category: "Blur & Sharpen",
                   params: [p("radius", "Motion Blur", 0...100, 0, "px"), p("angle", "Angle", -180...180, 0, "°")]),
        EffectSpec(id: "stylize.invert", displayName: "Invert", category: "Stylize", params: []),
        EffectSpec(id: "stylize.grain", displayName: "Film Grain", category: "Stylize",
                   params: [p("amount", "Amount", 0...1, 0), p("size", "Size", 0.5...4, 1.5)]),
        EffectSpec(id: "stylize.vignette", displayName: "Vignette", category: "Stylize", params: [
            p("amount", "Amount", -1...1, 0), p("midpoint", "Midpoint", 0...1, 0.5),
            p("roundness", "Roundness", -1...1, 0), p("feather", "Feather", 0...1, 0.5),
        ]),
        EffectSpec(id: "stylize.glow", displayName: "Glow", category: "Stylize", params: [
            p("intensity", "Glow", 0...1, 0), p("radius", "Radius", 0...100, 20, "px"),
            p("threshold", "Threshold", 0...1, 0.6), p("warmth", "Warmth", 0...1, 0),
        ]),
        EffectSpec(id: "key.chroma", displayName: "Chroma Key", category: "Key", params: [
            p("keyHue", "Key Hue", 0...1, 0.333), p("tolerance", "Tolerance", 0...1, 0),
            p("softness", "Softness", 0...1, 0.1), p("spill", "Spill", 0...1, 0.5),
        ]),
    ]

    public static let byId: [String: EffectSpec] = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    public static func spec(id: String) -> EffectSpec? { byId[id] }

    /// One line per non-color effect for apply_effect's description.
    static func agentCatalog() -> String {
        func n(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%g", v) }
        return all
            .filter { !$0.id.hasPrefix("color.") }
            .map { d in
                let params = d.params.map { p in
                    "\(p.key) (\(n(p.range.lowerBound))…\(n(p.range.upperBound))\(p.unit), default \(n(p.defaultValue)))"
                }.joined(separator: ", ")
                return "• \(d.id) — \(d.displayName): \(params.isEmpty ? "no params" : params)"
            }
            .joined(separator: "\n")
    }
}
