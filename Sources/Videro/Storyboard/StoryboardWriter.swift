import Foundation

struct StoryboardWriteRequest: DecodableToolArgs {
    var startOver: Bool?
    var parts: [NewPart]?
    var options: [Draft]?
    var removeParts: [String]?

    static let allowedKeys: Set<String> = ["startOver", "parts", "options", "removeParts"]

    struct NewPart: Decodable {
        var startFrame: Int
        var endFrame: Int
        var intent: String
        var direction: String?
        var options: [Draft]
        static let allowedKeys: Set<String> = ["startFrame", "endFrame", "intent", "direction", "options"]
    }

    struct Draft: Decodable {
        var part: String?
        var replaces: String?
        var fresh: Bool?
        var title: String
        var template: String?
        var layout: String?
        var overlay: String
        var zoom: [Double]?
        var cues: [String]?
        static let draftKeys: Set<String> = ["title", "template", "layout", "overlay", "zoom", "cues"]
        static let revisionKeys: Set<String> = draftKeys.union(["part", "replaces", "fresh"])
    }
}

struct StoryboardWord: Sendable, Equatable {
    let text: String
    let startFrame: Int
    let endFrame: Int
}

struct StoryboardTranscript {
    let words: [StoryboardWord]
    /// Files the words are missing from.
    let skipped: [String]
}

struct StoryboardContext {
    let timelineId: String
    let totalFrames: Int
    let words: [StoryboardWord]
    let templateIds: Set<String>
}

struct StoryboardWriteResult {
    var board: Storyboard
    var createdParts: [String] = []
    var createdOptions: [String] = []
    var removedParts: [String] = []
    var warnings: [String] = []
}

/// Validates a whole storyboard write before applying any of it.
enum StoryboardWriter {
    static let maxParts = 200
    static let maxOverlayLength = 20_000
    static let maxTextLength = 1_000

    static func apply(
        _ request: StoryboardWriteRequest,
        to existing: Storyboard?,
        context: StoryboardContext
    ) throws -> StoryboardWriteResult {
        let newParts = request.parts ?? []
        let newOptions = request.options ?? []
        let removals = request.removeParts ?? []
        guard !newParts.isEmpty || !newOptions.isEmpty || !removals.isEmpty else {
            throw ToolError("write_storyboard: pass parts, options or removeParts.")
        }

        var board: Storyboard
        if let existing, request.startOver != true {
            guard existing.timelineId == context.timelineId else {
                throw ToolError("The storyboard belongs to timeline \(existing.timelineId), not the active timeline. Switch to it, or pass startOver: true to replace the board.")
            }
            board = existing
        } else {
            guard !newParts.isEmpty else {
                throw ToolError("There is no storyboard yet: start one with parts.")
            }
            board = Storyboard(timelineId: context.timelineId)
            // The user's brief survives starting over on the same timeline.
            if let existing, existing.timelineId == context.timelineId {
                board.directionsOnly = existing.directionsOnly
                board.directions = existing.directions
            }
        }
        var result = StoryboardWriteResult(board: board)

        for (i, id) in removals.enumerated() {
            guard let p = board.parts.firstIndex(where: { $0.id == id }) else {
                throw ToolError("removeParts[\(i)]: no part \(id).")
            }
            board.parts[p].removed = true
            result.removedParts.append(id)
        }

        var roundByPart: [String: Int] = [:]
        for (i, draft) in newOptions.enumerated() {
            let path = "options[\(i)]"
            guard let partId = draft.part, let p = board.parts.firstIndex(where: { $0.id == partId }) else {
                throw ToolError("\(path).part: name an existing part id from get_storyboard.")
            }
            let part = board.parts[p]
            guard !part.removed else { throw ToolError("\(path): part \(partId) was removed.") }
            if let replaces = draft.replaces, !part.options.contains(where: { $0.id == replaces }) {
                throw ToolError("\(path).replaces: \(replaces) is not an option of \(partId).")
            }
            let round = roundByPart[partId] ?? ((part.options.map(\.round).max() ?? 0) + 1)
            roundByPart[partId] = round
            var option = try makeOption(draft, id: "\(partId)-\(part.options.count + 1)", round: round,
                                        part: part, context: context, path: path)
            option.replaces = draft.replaces
            option.fresh = draft.fresh ?? false
            board.parts[p].options.append(option)
            result.createdOptions.append(option.id)
        }

        var nextNumber = (board.parts.compactMap { Int($0.id.dropFirst()) }.max() ?? 0) + 1
        for (i, newPart) in newParts.enumerated() {
            let path = "parts[\(i)]"
            guard newPart.startFrame >= 0, newPart.startFrame < newPart.endFrame,
                  newPart.endFrame <= context.totalFrames else {
                throw ToolError("\(path): [\(newPart.startFrame), \(newPart.endFrame)) must lie inside the timeline's \(context.totalFrames) frames, with startFrame before endFrame.")
            }
            try checkText(newPart.intent, path: "\(path).intent")
            guard !newPart.options.isEmpty else { throw ToolError("\(path).options: give at least one option.") }
            var part = StoryboardPart(
                id: "B\(nextNumber)",
                startFrame: newPart.startFrame,
                endFrame: newPart.endFrame,
                intent: newPart.intent,
                line: line(in: newPart.startFrame..<newPart.endFrame, words: context.words),
                direction: newPart.direction,
                options: []
            )
            nextNumber += 1
            for (j, draft) in newPart.options.enumerated() {
                part.options.append(try makeOption(draft, id: "\(part.id)-\(j + 1)", round: 1,
                                                   part: part, context: context, path: "\(path).options[\(j)]"))
            }
            try checkDirection(of: part, on: board, context: context, path: path)
            if part.line.isEmpty { result.warnings.append("\(part.id) has no spoken words in its range.") }
            board.parts.append(part)
            result.createdParts.append(part.id)
            result.createdOptions += part.options.map(\.id)
        }
        guard board.parts.count <= maxParts else {
            throw ToolError("A storyboard holds at most \(maxParts) parts.")
        }
        let unanswered = board.directions.filter { board.part(answering: $0.id) == nil }.map(\.id)
        guard unanswered.isEmpty else {
            throw ToolError("Every direction needs a part: \(unanswered.joined(separator: ", ")) has none. Add a part with direction set for each, covering its frames (get_storyboard lists them).")
        }
        result.board = board
        return result
    }

    private static func checkDirection(of part: StoryboardPart, on board: Storyboard, context: StoryboardContext, path: String) throws {
        guard let id = part.direction else {
            if board.directionsOnly {
                throw ToolError("\(path).direction: the user asked for only their directions, so every new part must answer one.")
            }
            return
        }
        guard let direction = board.directions.first(where: { $0.id == id }) else {
            throw ToolError("\(path).direction: no direction \(id).")
        }
        guard board.part(answering: id) == nil else {
            throw ToolError("\(path).direction: \(id) already has a part. Revise that part's options instead.")
        }
        guard isCurrent(direction, words: context.words) else {
            throw ToolError("\(path).direction: the words under \(id) changed since the user added it. Ask the user to update their direction.")
        }
        guard part.startFrame <= direction.startFrame, part.endFrame >= direction.endFrame else {
            throw ToolError("\(path): must cover \(id)'s frames [\(direction.startFrame), \(direction.endFrame)).")
        }
        if let template = direction.template, let k = part.options.firstIndex(where: { $0.template != template }) {
            throw ToolError("\(path).options[\(k)].template: \(id) asks for template \(template).")
        }
    }

    static func isCurrent(_ direction: StoryboardDirection, words: [StoryboardWord]) -> Bool {
        line(in: direction.startFrame..<direction.endFrame, words: words) == direction.line
    }

    static func line(in range: Range<Int>, words: [StoryboardWord]) -> String {
        words.filter { range.contains($0.startFrame) }.map(\.text).joined(separator: " ")
    }

    /// The frame where `phrase` is first spoken inside `range`, or nil when it isn't said there.
    static func cueFrame(_ phrase: String, in range: Range<Int>, words: [StoryboardWord]) -> Int? {
        let wanted = phrase.split(whereSeparator: \.isWhitespace).map { normalized(String($0)) }.filter { !$0.isEmpty }
        guard !wanted.isEmpty else { return range.lowerBound }
        let window = words.filter { range.contains($0.startFrame) }
        guard window.count >= wanted.count else { return nil }
        let spoken = window.map { normalized($0.text) }
        for i in 0...(spoken.count - wanted.count) where Array(spoken[i..<(i + wanted.count)]) == wanted {
            return window[i].startFrame
        }
        return nil
    }

    private static func normalized(_ word: String) -> String {
        String(word.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    private static func makeOption(
        _ draft: StoryboardWriteRequest.Draft,
        id: String,
        round: Int,
        part: StoryboardPart,
        context: StoryboardContext,
        path: String
    ) throws -> StoryboardOption {
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw ToolError("\(path).title must not be empty.") }
        try checkText(title, path: "\(path).title")
        if let template = draft.template, !context.templateIds.contains(template) {
            throw ToolError("\(path).template: \(template) is not a bundled motion template.")
        }
        try checkOverlay(draft.overlay, path: "\(path).overlay")
        let cues = draft.cues ?? []
        for (k, cue) in cues.enumerated() {
            try checkText(cue, path: "\(path).cues[\(k)]")
            guard cueFrame(cue, in: part.startFrame..<part.endFrame, words: context.words) != nil else {
                throw ToolError("\(path).cues[\(k)]: '\(cue)' is not said between frames \(part.startFrame) and \(part.endFrame).")
            }
        }
        return StoryboardOption(
            id: id,
            round: round,
            title: title,
            template: draft.template,
            layout: draft.layout,
            overlay: draft.overlay,
            zoom: try zoom(draft.zoom, path: "\(path).zoom"),
            cues: cues
        )
    }

    private static func zoom(_ box: [Double]?, path: String) throws -> StoryboardZoom? {
        guard let box else { return nil }
        guard box.count == 4, box.allSatisfy({ (0...1).contains($0) }),
              box[2] > 0, box[3] > 0, box[0] + box[2] <= 1, box[1] + box[3] <= 1 else {
            throw ToolError("\(path) must be [x, y, width, height] as fractions of the canvas, inside 0…1.")
        }
        return StoryboardZoom(x: box[0], y: box[1], width: box[2], height: box[3])
    }

    private static func checkText(_ text: String, path: String) throws {
        guard text.count <= maxTextLength else { throw ToolError("\(path) is longer than \(maxTextLength) characters.") }
    }

    // Overlays are inert mockups: no scripts, embeds, forms or anything that loads a resource.
    private static let activeContent = try! NSRegularExpression(
        pattern: #"<\s*/?\s*(script|meta|link|base|iframe|frame|object|embed|form|img|image|video|audio|source)\b|\son\w+\s*=|\b(src|srcset|action)\s*=|href\s*=\s*(?!["']?#)|url\s*\((?!\s*["']?#)|@import|image-set"#,
        options: [.caseInsensitive]
    )

    static func checkOverlay(_ html: String, path: String) throws {
        guard html.count <= maxOverlayLength else {
            throw ToolError("\(path) is longer than \(maxOverlayLength) characters.")
        }
        let range = NSRange(html.startIndex..., in: html)
        if let match = activeContent.firstMatch(in: html, range: range), let found = Range(match.range, in: html) {
            throw ToolError("\(path): '\(html[found])' is not allowed. Overlays are static HTML and CSS with system fonts: no scripts, event handlers, images, links or url().")
        }
    }
}
