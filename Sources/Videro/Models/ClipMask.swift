import Foundation

/// A shape on a clip that limits effects to one area, or cuts the clip out to that area.
struct ClipMask: Codable, Sendable, Equatable, Identifiable {
    enum Shape: String, Codable, CaseIterable, Sendable {
        case rectangle, ellipse

        var displayName: String {
            switch self {
            case .rectangle: L10n.key("Rectangle")
            case .ellipse: L10n.key("Ellipse")
            }
        }
    }

    /// Position and size as 0–1 fractions of the clip's frame, origin top-left; rotation in clockwise degrees.
    struct Geometry: Codable, Sendable, Equatable {
        var centerX: Double = 0.5
        var centerY: Double = 0.5
        var width: Double = 0.5
        var height: Double = 0.5
        var rotation: Double = 0
    }

    struct Seed: Codable, Sendable, Equatable {
        var type: Shape = .rectangle
        var geometry = Geometry()
    }

    static let featherRange = 0.0...200.0
    static let expansionRange = -200.0...200.0

    var id: String = UUID().uuidString
    var name: String = ""
    var enabled: Bool = true
    var seed = Seed()
    /// Edge softness in pixels at 1080p; scales with the source.
    var feather: Double = 0
    /// Grows (positive) or shrinks (negative) the shape, in pixels at 1080p.
    var expansion: Double = 0
    var inverted: Bool = false
    /// Hides the clip outside the mask instead of only scoping effects to it.
    var removesBackground: Bool = false
    /// Effects applied only inside the mask.
    var effects: [Effect] = []

    init(shape: Shape = .rectangle, name: String = "") {
        self.name = name
        seed.type = shape
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, enabled, seed, feather, expansion, inverted, removesBackground, effects
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? true
        seed = (try? c.decode(Seed.self, forKey: .seed)) ?? Seed()
        feather = (try? c.decode(Double.self, forKey: .feather)) ?? 0
        expansion = (try? c.decode(Double.self, forKey: .expansion)) ?? 0
        inverted = (try? c.decode(Bool.self, forKey: .inverted)) ?? false
        removesBackground = (try? c.decode(Bool.self, forKey: .removesBackground)) ?? false
        effects = (try? c.decode([Effect].self, forKey: .effects)) ?? []
    }

    /// True when the mask changes nothing: it has no effects to scope and doesn't cut the clip out.
    var isInert: Bool { !enabled || (!removesBackground && !effects.contains(where: \.enabled)) }
}
