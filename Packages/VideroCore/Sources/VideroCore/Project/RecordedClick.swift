import CoreGraphics
import Foundation

/// A mouse click during a screen recording: when, in the movie's seconds, and where, as 0–1 of the frame from its top-left.
public struct RecordedClick: Codable, Sendable, Equatable {
    public enum Button: String, Codable, Sendable {
        case left, right, other
    }

    public var seconds: Double
    public var x: Double
    public var y: Double
    public var button: Button
    /// 2 for the second click of a double-click.
    public var count: Int

    public init(seconds: Double, x: Double, y: Double, button: Button, count: Int) {
        self.seconds = seconds
        self.x = x
        self.y = y
        self.button = button
        self.count = count
    }

    /// A global top-left screen point as 0–1 of the recorded area; nil outside it.
    public static func normalized(_ point: CGPoint, in frame: CGRect) -> CGPoint? {
        guard frame.width > 0, frame.height > 0, frame.contains(point) else { return nil }
        return CGPoint(x: (point.x - frame.minX) / frame.width, y: (point.y - frame.minY) / frame.height)
    }

    /// The clicks within a source range, as inspect_media reports them.
    public static func agentObjects(_ clicks: [RecordedClick], in range: ClosedRange<Double>) -> [[String: Any]] {
        clicks.filter { range.contains($0.seconds) }.map { click in
            var object: [String: Any] = ["seconds": click.seconds, "x": click.x, "y": click.y, "button": click.button.rawValue]
            if click.count > 1 { object["count"] = click.count }
            return object
        }
    }
}
