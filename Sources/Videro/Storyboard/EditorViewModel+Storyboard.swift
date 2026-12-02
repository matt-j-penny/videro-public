import CoreGraphics
import Foundation

/// Which way the storyboard sheet opens: straight to the board, or to the brief that plans it from the transcript.
enum StoryboardSheet: Identifiable {
    case board, brief
    var id: Self { self }
}

enum StoryboardCover: Hashable {
    case timeline, selection, directions
}

extension EditorViewModel {
    /// Choosing the verdict an option already has clears it.
    func toggleStoryboardVerdict(_ verdict: StoryboardVerdict, for optionId: String) {
        guard var board = storyboard,
              let p = board.part(owning: optionId),
              let current = board.parts[p].options.first(where: { $0.id == optionId }) else { return }
        board.setVerdict(current.verdict == verdict ? nil : verdict, for: optionId)
        storyboard = board
        onProjectCheckpointRequired?()
    }

    func setStoryboardNote(_ note: String, for optionId: String) {
        guard var board = storyboard,
              let p = board.part(owning: optionId),
              board.parts[p].options.first(where: { $0.id == optionId })?.note != note else { return }
        board.setNote(note, for: optionId)
        storyboard = board
        onProjectCheckpointRequired?()
    }

    /// Adds the user's direction over the words spoken in `range`; returns why it was refused, or nil.
    func addStoryboardDirection(over range: Range<Int>, words: [StoryboardWord], instruction: String, template: String? = nil) -> String? {
        let instruction = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instruction.isEmpty || template != nil else { return L10n.string("Describe the graphic or choose a template.") }
        guard instruction.count <= StoryboardWriter.maxTextLength else {
            return L10n.string("Shorten the description to \(StoryboardWriter.maxTextLength) characters.")
        }
        var board = storyboard ?? Storyboard(timelineId: activeTimelineId)
        guard board.timelineId == activeTimelineId, board.liveParts.isEmpty else {
            return L10n.string("Directions can only be added before the storyboard is created.")
        }
        if let overlap = board.direction(overlapping: range) {
            return L10n.string("Overlaps \(overlap.line).")
        }
        let line = StoryboardWriter.line(in: range, words: words)
        guard !line.isEmpty else { return L10n.string("Select spoken words.") }
        board.addDirection(startFrame: range.lowerBound, endFrame: range.upperBound, line: line, instruction: instruction, template: template)
        storyboard = board
        onProjectCheckpointRequired?()
        return nil
    }

    func removeStoryboardDirection(_ id: String) {
        guard var board = storyboard, board.directions.contains(where: { $0.id == id }) else { return }
        board.directions.removeAll { $0.id == id }
        storyboard = board
        onProjectCheckpointRequired?()
    }

    func requestStoryboard(cover: StoryboardCover) {
        let hasDirections = storyboard?.timelineId == activeTimelineId && storyboard?.directions.isEmpty == false
        if var board = storyboard, board.timelineId == activeTimelineId, board.directionsOnly != (cover == .directions) {
            board.directionsOnly = cover == .directions
            storyboard = board
            onProjectCheckpointRequired?()
        }
        let prompt: String
        switch (cover, validSelectedTimelineRange) {
        case (.directions, _):
            prompt = L10n.string("Create a storyboard of only my directions.")
        case (.selection, let range?):
            prompt = hasDirections
                ? L10n.string("Create a storyboard for frames \(range.startFrame) to \(range.endFrame) of this timeline, including my directions.")
                : L10n.string("Create a storyboard for frames \(range.startFrame) to \(range.endFrame) of this timeline.")
        default:
            prompt = hasDirections
                ? L10n.string("Create a storyboard for this timeline, including my directions.")
                : L10n.string("Create a storyboard for this timeline.")
        }
        agentPanelVisible = true
        agentService.send(text: prompt, mentions: [])
    }

    func applyStoryboardComments() {
        agentPanelVisible = true
        agentService.send(text: L10n.string("Apply my storyboard comments."), mentions: [])
    }

    /// The timeline's spoken words as the storyboard reads them. `skipped` names files with no transcript, and why.
    func storyboardTranscript(transcribing: Bool = true) async throws -> StoryboardTranscript {
        let session = TranscriptSession(language: nil, scope: .automatic, project: agentProjectState)
        let set = try await transcriptSet(for: session, transcribing: transcribing)
        let transcript = TranscriptTools.timelineTranscript(agentProjectState, session: session, transcripts: set)
        guard session.hasSameWordMapping(in: agentProjectState) else {
            throw ToolError("The timeline changed while its transcript was being read. Try again.")
        }
        return StoryboardTranscript(
            words: transcript.words.map { StoryboardWord(text: $0.text, startFrame: $0.startFrame, endFrame: $0.endFrame) },
            skipped: set.skipped.compactMap { $0["file"] as? String }
        )
    }

    func storyboardStill(timelineId: String, atFrame frame: Int) async throws -> CGImage {
        guard let timeline = timeline(for: timelineId) else { throw FrameCaptureError.timelineEmpty }
        let width = AppTheme.Storyboard.stillPixelWidth
        let size = CGSize(width: width, height: width * CGFloat(timeline.height) / CGFloat(max(timeline.width, 1)))
        return try await FrameCaptureRenderer.timelineImage(
            timeline,
            frame: min(max(frame, 0), max(timeline.totalFrames - 1, 0)),
            maximumSize: size,
            mediaURLs: mediaResolver.expectedURLMap(),
            resolveTimeline: timelineResolver(),
            missingMediaRefs: missingMediaRefs
        )
    }
}
