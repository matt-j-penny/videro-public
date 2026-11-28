import Foundation

/// One entry in a clip's ordered effect stack
public struct Effect: Codable, Sendable, Equatable, Identifiable {
    public var id: String = UUID().uuidString
    public var type: String
    public var enabled: Bool = true
    public var params: [String: EffectParam] = [:]

    public init(id: String = UUID().uuidString, type: String, enabled: Bool = true,
         params: [String: EffectParam] = [:]) {
        self.id = id
        self.type = type
        self.enabled = enabled
        self.params = params
    }

    private enum CodingKeys: String, CodingKey {
        case id, type, enabled, params
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString,
            type: try c.decode(String.self, forKey: .type),
            enabled: (try? c.decode(Bool.self, forKey: .enabled)) ?? true,
            params: (try? c.decode([String: EffectParam].self, forKey: .params)) ?? [:]
        )
    }
}

/// A single effect parameter
public struct EffectParam: Codable, Sendable, Equatable {
    public var value: Double?
    public var string: String?
    public var track: KeyframeTrack<Double>?

    public init(value: Double? = nil, string: String? = nil, track: KeyframeTrack<Double>? = nil) {
        self.value = value
        self.string = string
        self.track = track
    }

    /// Effective numeric value at a clip-relative frame offset.
    public func resolved(at offset: Int, default defaultValue: Double) -> Double {
        if let track, track.isActive {
            return track.sample(at: offset, fallback: value ?? defaultValue)
        }
        return value ?? defaultValue
    }
}

extension Effect {
    /// Convenience for static numeric params.
    public static func make(_ type: String, _ values: [String: Double] = [:]) -> Effect {
        Effect(type: type, params: values.mapValues { EffectParam(value: $0) })
    }
}

extension Effect {
    /// Canonical order the always-on adjustment sections insert their effects in.
    public static let canonicalOrder: [String] = [
        "color.exposure", "color.contrast", "color.highlightsShadows", "color.blacksWhites",
        "color.temperature", "color.vibrance", "color.saturation", "color.wheels", "color.curves",
        "color.hueCurves", "color.lut", "detail.clarity", "key.chroma", "blur.gaussian", "blur.sharpen",
        "blur.noiseReduction", "blur.motion", "stylize.invert", "stylize.grain", "stylize.vignette",
        "stylize.glow",
    ]

    public static func insertIndex(_ effects: [Effect], for id: String) -> Int {
        let rank = canonicalOrder.firstIndex(of: id) ?? Int.max
        return effects.firstIndex { (canonicalOrder.firstIndex(of: $0.type) ?? Int.max) > rank } ?? effects.count
    }
}
