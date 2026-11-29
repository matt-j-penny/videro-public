import Foundation

extension ToolExecutor {

    func removeWords(_ editor: EditorViewModel, _ args: [String: Any]) async throws -> ToolResult {
        let request = try TranscriptTools.removeWordsRequest(args)
        let reusesSession = lastTranscriptSession?.timelineId == editor.activeTimelineId
        let language = reusesSession ? nil : try await Self.parseLocale(args, path: "remove_words")?.identifier
        let session = try TranscriptTools.removeWordsSession(
            editor.agentProjectState, request, remembered: lastTranscriptSession, language: language
        )
        let transcript = try await timelineTranscript(editor, session: session)
        var loudness: [String: (start: Int, frames: [Float])] = [:]
        for clipId in try TranscriptTools.removeWordsClipIds(request, transcript: transcript) {
            loudness[clipId] = await frameLoudness(editor, clipId: clipId)
        }
        return apply(try TranscriptTools.removeWords(editor.agentProjectState, request, transcript: transcript, loudness: loudness), to: editor)
    }

    /// Peak loudness of the clip's source audio for each timeline frame it covers.
    func frameLoudness(_ editor: EditorViewModel, clipId: String) async -> (start: Int, frames: [Float])? {
        guard let location = editor.findClip(id: clipId) else { return nil }
        let clip = editor.timeline.tracks[location.trackIndex].clips[location.clipIndex]
        let fps = editor.timeline.fps
        guard let range = ClipLoudness.sourceRange(of: clip, fps: fps),
              let url = editor.mediaResolver.resolveURL(for: clip.mediaRef),
              let envelope = try? await AudioEnvelopeExtractor.extract(from: url, range: range) else { return nil }
        return ClipLoudness.frames(of: clip, fps: fps, envelope: envelope)
    }

    func removeSilence(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        let request = try SilenceTools.removeSilenceRequest(editor.agentProjectState, args, defaults: editor.silenceRemovalSettings)
        do {
            let edit = try SilenceTools.removeSilence(editor.agentProjectState, request) {
                editor.deadAirMask(for: $0, settings: request.settings)
            }
            return apply(edit, to: editor)
        } catch let error as ToolError {
            if let notice = error.notice { editor.refuseRipple(reason: notice) }
            throw error
        }
    }
}
