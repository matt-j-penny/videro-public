import Foundation

/// How a clip's speed varies along its length. The curve only shapes the speed: its average is always 1,
/// so `Clip.speed` stays the clip's average speed and every duration and trim calculation is unchanged.
public struct SpeedCurve: Codable, Sendable, Equatable {
    public struct Point: Codable, Sendable, Equatable {
        /// Where along the clip, 0 (start) through 1 (end).
        public var position: Double
        /// Speed relative to the clip's other points; only ratios between points matter.
        public var factor: Double

        public init(position: Double, factor: Double) {
            self.position = position
            self.factor = factor
        }
    }

    public static let factorRange = 0.1...10.0

    public private(set) var points: [Point]

    /// Nil when the points describe a constant speed, which needs no curve.
    public init?(points: [Point]) {
        let cleaned = points
            .filter { $0.position.isFinite && $0.factor.isFinite }
            .map { Point(position: min(1, max(0, $0.position)),
                         factor: min(Self.factorRange.upperBound, max(Self.factorRange.lowerBound, $0.factor))) }
            .sorted { $0.position < $1.position }
        guard let first = cleaned.first, cleaned.contains(where: { abs($0.factor - first.factor) > 0.0001 }) else {
            return nil
        }
        self.points = cleaned
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.container(keyedBy: CodingKeys.self).decode([Point].self, forKey: .points)
        guard let curve = SpeedCurve(points: raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "constant speed curve"))
        }
        self = curve
    }

    // MARK: - Shape

    /// Unnormalized speed at `u` in 0…1: linear between points, flat before the first and after the last.
    private func rawFactor(at u: Double) -> Double {
        guard let first = points.first, let last = points.last else { return 1 }
        if u <= first.position { return first.factor }
        if u >= last.position { return last.factor }
        for (a, b) in zip(points, points.dropFirst()) where u <= b.position {
            let span = b.position - a.position
            guard span > 0 else { return b.factor }
            return a.factor + (b.factor - a.factor) * (u - a.position) / span
        }
        return last.factor
    }

    /// Area under the unnormalized curve from 0 to `u`.
    private func rawArea(to u: Double) -> Double {
        let u = min(1, max(0, u))
        var area = 0.0
        var previous = 0.0
        for stop in points.map(\.position) + [1] where stop > previous {
            let end = min(stop, u)
            if end > previous {
                area += (rawFactor(at: previous) + rawFactor(at: end)) / 2 * (end - previous)
            }
            previous = stop
            if stop >= u { break }
        }
        return area
    }

    private var totalArea: Double { max(rawArea(to: 1), .leastNonzeroMagnitude) }

    /// Speed multiplier at `u`, scaled so the average over the clip is 1.
    public func multiplier(at u: Double) -> Double {
        rawFactor(at: min(1, max(0, u))) / totalArea
    }

    /// Fraction of the clip's source that has played by the time fraction `u` of the clip has.
    public func sourceFraction(at u: Double) -> Double {
        if u <= 0 { return 0 }
        if u >= 1 { return 1 }
        return rawArea(to: u) / totalArea
    }

    /// Inverse of `sourceFraction(at:)`: how far through the clip a given fraction of its source plays.
    public func clipFraction(atSourceFraction s: Double) -> Double {
        if s <= 0 { return 0 }
        if s >= 1 { return 1 }
        var low = 0.0, high = 1.0
        for _ in 0..<40 {
            let mid = (low + high) / 2
            if sourceFraction(at: mid) < s { low = mid } else { high = mid }
        }
        return (low + high) / 2
    }

    /// The part of this curve between clip fractions `start` and `end`, as its own curve.
    public func slice(from start: Double, to end: Double) -> SpeedCurve? {
        guard end > start else { return nil }
        let inner = points.filter { $0.position > start && $0.position < end }
        let stops = [start] + inner.map(\.position) + [end]
        return SpeedCurve(points: stops.map {
            Point(position: ($0 - start) / (end - start), factor: rawFactor(at: $0))
        })
    }

    // MARK: - Presets

    public enum Preset: String, CaseIterable, Sendable {
        case rampUp, rampDown, slowMiddle, fastMiddle

        public var displayName: String {
            switch self {
            case .rampUp: L10n.key("Ramp Up")
            case .rampDown: L10n.key("Ramp Down")
            case .slowMiddle: L10n.key("Slow Middle")
            case .fastMiddle: L10n.key("Fast Middle")
            }
        }

        public var curve: SpeedCurve {
            let points: [Point] = switch self {
            case .rampUp: [.init(position: 0, factor: 0.5), .init(position: 1, factor: 2)]
            case .rampDown: [.init(position: 0, factor: 2), .init(position: 1, factor: 0.5)]
            case .slowMiddle: [.init(position: 0, factor: 2), .init(position: 0.35, factor: 0.5),
                               .init(position: 0.65, factor: 0.5), .init(position: 1, factor: 2)]
            case .fastMiddle: [.init(position: 0, factor: 0.5), .init(position: 0.35, factor: 2),
                               .init(position: 0.65, factor: 2), .init(position: 1, factor: 0.5)]
            }
            return SpeedCurve(points: points)!
        }
    }
}

extension Clip {
    /// Source frames played, from the clip's first frame, by `offset` timeline frames into the clip.
    public func sourceFramesPlayed(atTimelineOffset offset: Double) -> Double {
        let total = Double(durationFrames) * speed
        guard durationFrames > 0 else { return 0 }
        let u = min(1, max(0, offset / Double(durationFrames)))
        return total * (speedCurve?.sourceFraction(at: u) ?? u)
    }

    /// Timeline frames into the clip at which `sourceFrames` of its source have played.
    public func timelineOffset(atSourceFramesPlayed sourceFrames: Double) -> Double {
        let total = Double(durationFrames) * speed
        guard total > 0 else { return 0 }
        let s = min(1, max(0, sourceFrames / total))
        return Double(durationFrames) * (speedCurve?.clipFraction(atSourceFraction: s) ?? s)
    }
}
