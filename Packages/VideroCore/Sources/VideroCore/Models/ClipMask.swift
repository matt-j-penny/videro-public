import Foundation

/// A shape on a clip that limits effects to one area, or cuts the clip out to that area.
public struct ClipMask: Codable, Sendable, Equatable, Identifiable {
    public enum Shape: String, Codable, CaseIterable, Sendable {
        case rectangle, ellipse

        public var displayName: String {
            switch self {
            case .rectangle: L10n.key("Rectangle")
            case .ellipse: L10n.key("Ellipse")
            }
        }
    }

    /// Position and size as 0–1 fractions of the clip's frame, origin top-left; rotation in clockwise degrees.
    public struct Geometry: Codable, Sendable, Equatable {
        public var centerX: Double = 0.5
        public var centerY: Double = 0.5
        public var width: Double = 0.5
        public var height: Double = 0.5
        public var rotation: Double = 0

        public init(
            centerX: Double = 0.5,
            centerY: Double = 0.5,
            width: Double = 0.5,
            height: Double = 0.5,
            rotation: Double = 0
        ) {
            self.centerX = centerX
            self.centerY = centerY
            self.width = width
            self.height = height
            self.rotation = rotation
        }
    }

    public struct Seed: Codable, Sendable, Equatable {
        public var type: Shape = .rectangle
        public var geometry = Geometry()
    }

    public static let featherRange = 0.0...200.0
    public static let expansionRange = -200.0...200.0

    public var id: String = UUID().uuidString
    public var name: String = ""
    public var enabled: Bool = true
    public var seed = Seed()
    /// Edge softness in pixels at 1080p; scales with the source.
    public var feather: Double = 0
    /// Grows (positive) or shrinks (negative) the shape, in pixels at 1080p.
    public var expansion: Double = 0
    public var inverted: Bool = false
    /// Hides the clip outside the mask instead of only scoping effects to it.
    public var removesBackground: Bool = false
    /// Effects applied only inside the mask.
    public var effects: [Effect] = []

    public init(shape: Shape = .rectangle, name: String = "") {
        self.name = name
        seed.type = shape
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, enabled, seed, feather, expansion, inverted, removesBackground, effects
    }

    public init(from decoder: Decoder) throws {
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
    public var isInert: Bool { !enabled || (!removesBackground && !effects.contains(where: \.enabled)) }
}
