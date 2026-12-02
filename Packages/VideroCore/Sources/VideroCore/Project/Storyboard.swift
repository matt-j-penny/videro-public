import Foundation

/// A review board for a timeline's motion graphics: one part per graphic, each with options the user accepts or comments on.
public struct Storyboard: Codable, Sendable, Equatable {
    public var timelineId: String
    /// Set when the user asked for a board of only their directions: every part must answer one.
    public var directionsOnly = false
    public var directions: [StoryboardDirection] = []
    public var parts: [StoryboardPart] = []

    public init(timelineId: String, directionsOnly: Bool = false, directions: [StoryboardDirection] = [], parts: [StoryboardPart] = []) {
        self.timelineId = timelineId
        self.directionsOnly = directionsOnly
        self.directions = directions
        self.parts = parts
    }

    public var liveParts: [StoryboardPart] { parts.filter { !$0.removed } }

    public func part(answering directionId: String) -> StoryboardPart? {
        liveParts.first { $0.direction == directionId }
    }

    public func direction(overlapping range: Range<Int>) -> StoryboardDirection? {
        directions.first { $0.startFrame < range.upperBound && range.lowerBound < $0.endFrame }
    }

    public mutating func addDirection(startFrame: Int, endFrame: Int, line: String, instruction: String, template: String? = nil) {
        let next = (directions.compactMap { Int($0.id.dropFirst()) }.max() ?? 0) + 1
        directions.append(StoryboardDirection(id: "D\(next)", startFrame: startFrame, endFrame: endFrame,
                                              line: line, instruction: instruction, template: template))
        directions.sort { $0.startFrame < $1.startFrame }
    }

    public func part(owning optionId: String) -> Int? {
        parts.firstIndex { $0.options.contains { $0.id == optionId } }
    }

    public mutating func setVerdict(_ verdict: StoryboardVerdict?, for optionId: String) {
        guard let p = part(owning: optionId) else { return }
        for i in parts[p].options.indices {
            if parts[p].options[i].id == optionId {
                parts[p].options[i].verdict = verdict
            } else if verdict == .accept, parts[p].options[i].verdict == .accept {
                parts[p].options[i].verdict = nil
            }
        }
    }

    public mutating func setNote(_ note: String, for optionId: String) {
        guard let p = part(owning: optionId),
              let o = parts[p].options.firstIndex(where: { $0.id == optionId }) else { return }
        parts[p].options[o].note = note
    }

    /// Options asked to be revised or replaced that no later option answers yet.
    public var pendingJobs: [StoryboardJob] {
        liveParts.flatMap { part in
            part.options.compactMap { option -> StoryboardJob? in
                guard let verdict = option.verdict, verdict != .accept,
                      !part.options.contains(where: { $0.replaces == option.id }) else { return nil }
                return StoryboardJob(partId: part.id, optionId: option.id, verdict: verdict)
            }
        }
    }
}

public struct StoryboardPart: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var startFrame: Int
    public var endFrame: Int
    public var intent: String
    /// The spoken words in the part when it was written; a different line now means the timeline changed.
    public var line: String
    public var removed = false
    /// The user's direction this part answers.
    public var direction: String?
    public var options: [StoryboardOption]

    public init(id: String, startFrame: Int, endFrame: Int, intent: String, line: String, removed: Bool = false, direction: String? = nil, options: [StoryboardOption]) {
        self.id = id
        self.startFrame = startFrame
        self.endFrame = endFrame
        self.intent = intent
        self.line = line
        self.removed = removed
        self.direction = direction
        self.options = options
    }

    public var accepted: StoryboardOption? { options.first { $0.verdict == .accept } }

    public func replacement(of optionId: String) -> StoryboardOption? {
        options.first { $0.replaces == optionId }
    }
}

/// A passage of the transcript the user wants a graphic for: a template, a description, or both.
public struct StoryboardDirection: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var startFrame: Int
    public var endFrame: Int
    /// The spoken words when the direction was added; a different line now means the timeline changed.
    public var line: String
    public var instruction: String
    public var template: String?

    public init(id: String, startFrame: Int, endFrame: Int, line: String, instruction: String, template: String? = nil) {
        self.id = id
        self.startFrame = startFrame
        self.endFrame = endFrame
        self.line = line
        self.instruction = instruction
        self.template = template
    }
}

public struct StoryboardOption: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var round: Int
    public var replaces: String?
    public var fresh = false
    public var title: String
    public var template: String?
    public var layout: String?
    /// Static HTML/CSS drawn over the frame at canvas size: the mockup of the graphic.
    public var overlay: String
    public var zoom: StoryboardZoom?
    public var cues: [String]
    public var verdict: StoryboardVerdict?
    public var note = ""

    public init(id: String, round: Int, replaces: String? = nil, fresh: Bool = false, title: String, template: String? = nil, layout: String? = nil, overlay: String, zoom: StoryboardZoom? = nil, cues: [String], verdict: StoryboardVerdict? = nil, note: String = "") {
        self.id = id
        self.round = round
        self.replaces = replaces
        self.fresh = fresh
        self.title = title
        self.template = template
        self.layout = layout
        self.overlay = overlay
        self.zoom = zoom
        self.cues = cues
        self.verdict = verdict
        self.note = note
    }
}

/// The region of the canvas the camera zooms to, as fractions of its width and height.
public struct StoryboardZoom: Codable, Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var scale: Double { min(1 / width, 1 / height) }

    /// Offset for a still scaled by `scale` from its top-left so the box sits centred, without showing past the canvas edge.
    public func offset(in size: CGSize) -> CGSize {
        let s = scale
        func centred(_ origin: Double, _ length: Double, _ extent: Double) -> Double {
            min(0, max(extent * (1 - s), extent / 2 - (origin + length / 2) * extent * s))
        }
        return CGSize(width: centred(x, width, size.width), height: centred(y, height, size.height))
    }
}

public enum StoryboardVerdict: String, Codable, Sendable {
    case accept
    case revise
    case newIdea = "new_idea"
}

public struct StoryboardJob: Equatable, Sendable {
    public let partId: String
    public let optionId: String
    public let verdict: StoryboardVerdict

    public init(partId: String, optionId: String, verdict: StoryboardVerdict) {
        self.partId = partId
        self.optionId = optionId
        self.verdict = verdict
    }
}
