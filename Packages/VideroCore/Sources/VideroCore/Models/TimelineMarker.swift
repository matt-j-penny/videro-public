import Foundation

public struct TimelineMarker: Codable, Sendable, Equatable, Hashable, Identifiable {
    public enum Status: String, Codable, Sendable, CaseIterable {
        case open
        case review
        case resolved
    }

    public static let maximumNameLength = 120
    public static let maximumCommentLength = 4_000
    public static let defaultColor = TextStyle.RGBA(r: 0, g: 0.478, b: 1, a: 1)

    public var id: String = UUID().uuidString
    public var name: String
    public var startFrame: Int
    public var durationFrames: Int = 0
    public var color: TextStyle.RGBA = defaultColor
    public var comment: String = ""
    public var status: Status = .open

    /// Resolved markers stay in the project as feedback but leave the timeline.
    public var showsOnTimeline: Bool { status != .resolved }

    public init(
        id: String = UUID().uuidString,
        name: String,
        startFrame: Int,
        durationFrames: Int = 0,
        color: TextStyle.RGBA = defaultColor,
        comment: String = "",
        status: Status = .open
    ) {
        self.id = id
        self.name = name
        self.startFrame = startFrame
        self.durationFrames = durationFrames
        self.color = color
        self.comment = comment
        self.status = status
    }

    public static func displayOrder(_ a: TimelineMarker, _ b: TimelineMarker) -> Bool {
        (a.startFrame, a.id) < (b.startFrame, b.id)
    }

    public var endFrame: Int { startFrame + durationFrames }
    public var isRange: Bool { durationFrames > 0 }
    /// Frames a drag snaps to: both ends of a range, or the marker's frame.
    public var snapFrames: [Int] { isRange ? [startFrame, endFrame] : [startFrame] }

    /// The marker dragged on the ruler so `frame` is its start, or with `movingEnd` its end; never before frame 0 or its start.
    public func dragged(to frame: Int, movingEnd: Bool) -> TimelineMarker {
        var marker = self
        if movingEnd {
            marker.durationFrames = max(startFrame, frame) - startFrame
        } else {
            marker.startFrame = max(0, frame)
        }
        return marker
    }

    /// Offsets from the dragged frame that snap during a ruler drag.
    public func dragSnapProbes(movingEnd: Bool) -> [Int] {
        movingEnd ? [0] : [0, durationFrames]
    }

    /// Marks the marker as dictated and adds the text to the comment, after any existing comment.
    public mutating func applyVoiceNote(_ transcript: String, color: TextStyle.RGBA) {
        self.color = color
        let text = transcript.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !text.isEmpty else { return }
        let combined = comment.isEmpty ? text : comment + "\n" + text
        comment = String(combined.prefix(Self.maximumCommentLength))
    }

    public func intersects(_ range: Range<Int>) -> Bool {
        isRange
            ? startFrame < range.upperBound && endFrame > range.lowerBound
            : range.contains(startFrame)
    }

    public mutating func rescaleFrames(by scale: Double) {
        let scaledEnd = Int((Double(endFrame) * scale).rounded())
        startFrame = max(0, Int((Double(startFrame) * scale).rounded()))
        durationFrames = isRange ? max(1, scaledEnd - startFrame) : 0
    }
}

extension TimelineMarker {
    private enum CodingKeys: String, CodingKey {
        case id, name, startFrame, durationFrames, color, comment, status
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try values.decode(String.self, forKey: .id),
            name: try values.decode(String.self, forKey: .name),
            startFrame: try values.decode(Int.self, forKey: .startFrame),
            durationFrames: try values.decode(Int.self, forKey: .durationFrames),
            color: try values.decode(TextStyle.RGBA.self, forKey: .color),
            comment: try values.decode(String.self, forKey: .comment),
            status: try values.decodeIfPresent(Status.self, forKey: .status) ?? .open
        )
    }
}

public enum TimelineMarkerValidationError: Error, Equatable {
    case invalidName
    case invalidComment
    case invalidRange
}
