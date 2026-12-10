import Foundation

extension EditorViewModel {
    /// Cuts `indices` of the timeline transcript the user is reading as one undoable action; returns why it was refused, or nil.
    func cutTranscriptWords(_ indices: ClosedRange<Int>, seen words: [StoryboardWord]) async -> String? {
        let start = agentProjectState
        let session = TranscriptSession(language: nil, scope: .automatic, project: start)
        do {
            let transcripts = try await transcriptSet(for: session, transcribing: false)
            let transcript = TranscriptTools.timelineTranscript(start, session: session, transcripts: transcripts)
            guard transcript.words.map({ StoryboardWord(text: $0.text, startFrame: $0.startFrame, endFrame: $0.endFrame) }) == words else {
                return L10n.string("The transcript changed. Select the words again.")
            }
            let request = RemoveWordsRequest(spans: [(indices.lowerBound, indices.upperBound)], matches: nil, aggressiveness: .balanced)
            var loudness: [String: (start: Int, frames: [Float])] = [:]
            for clipId in try TranscriptTools.removeWordsClipIds(request, transcript: transcript) {
                loudness[clipId] = await clipFrameLoudness(clipId: clipId)
            }
            try Task.checkCancellation()
            guard activeTimelineId == start.timeline.id, timeline == start.timeline else {
                return L10n.string("The timeline changed. Select the words again.")
            }
            let edit = try TranscriptTools.removeWords(start, request, transcript: transcript, loudness: loudness)
            commit(AgentEdit(actionName: "Cut Words", timeline: edit.timeline))
            return nil
        } catch is CancellationError {
            return nil
        } catch let error as ToolError {
            Log.editor.error("script cut failed timelineId=\(start.timeline.id): \(error.message)")
            return error.notice ?? error.message
        } catch {
            Log.editor.error("script cut failed timelineId=\(start.timeline.id): \(error.localizedDescription)")
            return error.localizedDescription
        }
    }

    /// Peak loudness of the clip's source audio for each timeline frame it covers.
    func clipFrameLoudness(clipId: String) async -> (start: Int, frames: [Float])? {
        guard let location = findClip(id: clipId) else { return nil }
        let clip = timeline.tracks[location.trackIndex].clips[location.clipIndex]
        let fps = timeline.fps
        guard let range = ClipLoudness.sourceRange(of: clip, fps: fps),
              let url = mediaResolver.resolveURL(for: clip.mediaRef),
              let envelope = try? await AudioEnvelopeExtractor.extract(from: url, range: range) else { return nil }
        return ClipLoudness.frames(of: clip, fps: fps, envelope: envelope)
    }
}
