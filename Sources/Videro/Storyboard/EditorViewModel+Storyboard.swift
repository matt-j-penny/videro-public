import CoreGraphics
import Foundation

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

    func requestStoryboard(coveringSelection: Bool) {
        let prompt: String
        if coveringSelection, let range = validSelectedTimelineRange {
            prompt = L10n.string("Create a storyboard for frames \(range.startFrame) to \(range.endFrame) of this timeline.")
        } else {
            prompt = L10n.string("Create a storyboard for this timeline.")
        }
        agentPanelVisible = true
        agentService.send(text: prompt, mentions: [])
    }

    func applyStoryboardComments() {
        agentPanelVisible = true
        agentService.send(text: L10n.string("Apply my storyboard comments."), mentions: [])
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
