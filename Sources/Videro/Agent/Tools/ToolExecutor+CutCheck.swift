import Foundation

extension ToolExecutor {
    func checkCuts(_ editor: EditorViewModel, _ args: [String: Any]) async throws -> ToolResult {
        let request = try CutCheckTools.request(
            editor.agentProjectState, args, defaultMinimumPause: editor.silenceRemovalSettings.minimumPauseSeconds
        )
        let fps = editor.timeline.fps
        let timelineId = editor.activeTimelineId
        var loudness: [String: (start: Int, frames: [Float])] = [:]
        for clip in request.clips where clip.durationFrames > 0 {
            try Task.checkCancellation()
            loudness[clip.id] = await frameLoudness(editor, clipId: clip.id)
        }
        try Task.checkCancellation()
        guard editor.activeTimelineId == timelineId,
              editor.timeline.tracks.indices.contains(request.trackIndex),
              editor.timeline.tracks[request.trackIndex].clips.sorted(by: { $0.startFrame < $1.startFrame }) == request.clips else {
            throw ToolError("check_cuts: the track changed while its audio was measured. Run check_cuts again.")
        }
        return .ok(try await Self.cutCheckReport(request, fps: fps, loudness: loudness))
    }

    @concurrent
    private static func cutCheckReport(
        _ request: CheckCutsRequest,
        fps: Int,
        loudness: [String: (start: Int, frames: [Float])]
    ) async throws -> String {
        try CutCheckTools.report(request, fps: fps, loudness: loudness)
    }
}
