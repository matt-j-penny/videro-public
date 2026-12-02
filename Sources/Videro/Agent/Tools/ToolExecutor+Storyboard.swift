import Foundation

extension ToolExecutor {
    func writeStoryboard(_ editor: EditorViewModel, _ args: [String: Any]) async throws -> ToolResult {
        let request: StoryboardWriteRequest = try decodeToolArgs(args, path: "write_storyboard")
        try Self.validateStoryboardKeys(args)
        let templateIds = Set(try await MotionTemplateCatalog.shared.load().templates.map(\.id))
        let words = try await editor.storyboardTranscript().words
        let context = StoryboardContext(
            timelineId: editor.activeTimelineId,
            totalFrames: editor.timeline.totalFrames,
            words: words,
            templateIds: templateIds
        )
        let result = try StoryboardWriter.apply(request, to: editor.storyboard, context: context)
        editor.storyboard = result.board
        if editor.storyboardSheet == nil { editor.storyboardSheet = .board }
        editor.onProjectCheckpointRequired?()

        var payload: [String: Any] = [
            "created": ["parts": result.createdParts, "options": result.createdOptions],
            "parts": result.board.liveParts.count,
            "pendingJobs": result.board.pendingJobs.count,
        ]
        if !result.removedParts.isEmpty { payload["removed"] = result.removedParts }
        if !result.warnings.isEmpty { payload["warnings"] = result.warnings }
        return .ok(agentJSONString(payload) ?? "{}")
    }

    func getStoryboard(_ editor: EditorViewModel, _ args: [String: Any]) async throws -> ToolResult {
        try validateUnknownKeys(args, allowed: [], path: "get_storyboard")
        guard let board = editor.storyboard else {
            return .ok(agentJSONString([
                "exists": false,
                "note": "No storyboard yet. Read the storyboard skill, then create one with write_storyboard.",
            ]) ?? "{}")
        }
        var currentWords: [StoryboardWord]?
        var transcriptError: String?
        if board.timelineId == editor.activeTimelineId {
            do { currentWords = try await editor.storyboardTranscript().words } catch {
                transcriptError = (error as? ToolError)?.message ?? error.localizedDescription
            }
        }
        guard let board = editor.storyboard else { throw ToolError("The storyboard was removed while it was being read.") }

        let parts: [[String: Any]] = board.parts.map { part in
            var row: [String: Any] = [
                "id": part.id,
                "startFrame": part.startFrame,
                "endFrame": part.endFrame,
                "intent": part.intent,
                "line": part.line,
                "options": part.options.map { Self.storyboardOptionPayload($0, in: part) },
            ]
            if part.removed { row["removed"] = true }
            if let direction = part.direction { row["direction"] = direction }
            if let currentWords,
               StoryboardWriter.line(in: part.startFrame..<part.endFrame, words: currentWords) != part.line {
                row["timelineChanged"] = true
            }
            return row
        }
        let jobs: [[String: Any]] = board.pendingJobs.compactMap { job in
            guard let part = board.parts.first(where: { $0.id == job.partId }),
                  let option = part.options.first(where: { $0.id == job.optionId }) else { return nil }
            var row: [String: Any] = [
                "action": job.verdict.rawValue,
                "part": part.id,
                "option": option.id,
                "note": option.note,
            ]
            switch job.verdict {
            case .revise:
                row["earlierNotes"] = Self.earlierNotes(of: option, in: part)
            case .newIdea:
                row["previousIdeas"] = part.options.map(\.title)
            case .accept:
                break
            }
            return row
        }
        let directions: [[String: Any]] = board.directions.map { direction in
            var row: [String: Any] = [
                "id": direction.id,
                "startFrame": direction.startFrame,
                "endFrame": direction.endFrame,
                "line": direction.line,
                "instruction": direction.instruction,
            ]
            if let template = direction.template { row["template"] = template }
            if let part = board.part(answering: direction.id) { row["coveredBy"] = part.id }
            if let currentWords, !StoryboardWriter.isCurrent(direction, words: currentWords) { row["stale"] = true }
            return row
        }
        var payload: [String: Any] = [
            "exists": true,
            "timelineId": board.timelineId,
            "onActiveTimeline": board.timelineId == editor.activeTimelineId,
            "directionsOnly": board.directionsOnly,
            "directions": directions,
            "parts": parts,
            "jobs": jobs,
            "accepted": board.liveParts.compactMap { part in
                part.accepted.map { ["part": part.id, "option": $0.id] }
            },
        ]
        if let transcriptError { payload["transcriptError"] = transcriptError }
        return .ok(agentJSONString(payload) ?? "{}")
    }

    private static func validateStoryboardKeys(_ args: [String: Any]) throws {
        for (i, raw) in (args["parts"] as? [Any] ?? []).enumerated() {
            guard let part = raw as? [String: Any] else { continue }
            try validateUnknownKeys(part, allowed: StoryboardWriteRequest.NewPart.allowedKeys, path: "parts[\(i)]")
            for (j, option) in (part["options"] as? [Any] ?? []).enumerated() {
                guard let option = option as? [String: Any] else { continue }
                try validateUnknownKeys(option, allowed: StoryboardWriteRequest.Draft.draftKeys, path: "parts[\(i)].options[\(j)]")
            }
        }
        for (i, raw) in (args["options"] as? [Any] ?? []).enumerated() {
            guard let option = raw as? [String: Any] else { continue }
            try validateUnknownKeys(option, allowed: StoryboardWriteRequest.Draft.revisionKeys, path: "options[\(i)]")
        }
    }

    private static func storyboardOptionPayload(_ option: StoryboardOption, in part: StoryboardPart) -> [String: Any] {
        var row: [String: Any] = [
            "id": option.id,
            "round": option.round,
            "title": option.title,
            "overlay": option.overlay,
            "cues": option.cues,
        ]
        if let replaces = option.replaces { row["replaces"] = replaces }
        if option.fresh { row["fresh"] = true }
        if let template = option.template { row["template"] = template }
        if let layout = option.layout { row["layout"] = layout }
        if let zoom = option.zoom { row["zoom"] = [zoom.x, zoom.y, zoom.width, zoom.height] }
        if let verdict = option.verdict { row["verdict"] = verdict.rawValue }
        if !option.note.isEmpty { row["note"] = option.note }
        if let replacement = part.replacement(of: option.id) { row["replacedBy"] = replacement.id }
        return row
    }

    private static func earlierNotes(of option: StoryboardOption, in part: StoryboardPart) -> [String] {
        var notes: [String] = []
        var cursor = option.replaces
        while let id = cursor, let earlier = part.options.first(where: { $0.id == id }) {
            if !earlier.note.isEmpty { notes.insert(earlier.note, at: 0) }
            cursor = earlier.replaces
        }
        return notes
    }
}
