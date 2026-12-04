import Foundation

extension EditorViewModel {
    /// The active profile's cutting, or the defaults with the editor's own minimum pause.
    var activeCutting: EditingProfile.Cutting {
        if let cutting = EditingProfileStore.shared.activeProfile?.cutting { return cutting }
        var cutting = EditingProfile.Cutting()
        cutting.minimumPauseSeconds = silenceRemovalSettings.minimumPauseSeconds
        return cutting
    }

    func requestRoughCut() {
        let prompt: String
        if let range = validSelectedTimelineRange {
            prompt = L10n.string("Rough cut frames \(range.startFrame) to \(range.endFrame) of this timeline.")
        } else {
            prompt = L10n.string("Rough cut this timeline.")
        }
        agentPanelVisible = true
        agentService.send(text: prompt, mentions: [])
    }

    /// Rough cuts the active timeline in Videro, without the agent, as one undoable action.
    func roughCut() {
        guard roughCutTask == nil else { return }
        isRoughCutting = true
        let progress = MediaPanelToast(message: L10n.string("Rough cutting…"), kind: .progress)
        mediaPanelToast = progress
        roughCutTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                roughCutTask = nil
                isRoughCutting = false
            }
            do {
                mediaPanelToast = try await performRoughCut()
            } catch is CancellationError {
                if mediaPanelToast == progress { mediaPanelToast = nil }
            } catch let error as ToolError {
                Log.editor.error("rough cut failed timelineId=\(activeTimelineId): \(error.message)")
                mediaPanelToast = MediaPanelToast(message: error.notice ?? error.message)
            } catch {
                Log.editor.error("rough cut failed timelineId=\(activeTimelineId): \(error.localizedDescription)")
                mediaPanelToast = MediaPanelToast(message: error.localizedDescription)
            }
        }
    }

    func cancelRoughCut() {
        roughCutTask?.cancel()
    }

    private func performRoughCut() async throws -> MediaPanelToast {
        let start = agentProjectState
        let cutting = activeCutting
        let session = TranscriptSession(language: nil, scope: .automatic, project: start)
        let sources = session.scope.targets(in: start).reduce(into: [String: URL]()) { sources, clip in
            guard let location = start.timeline.location(ofClip: clip.id),
                  start.timeline.tracks[location.trackIndex].type == .audio,
                  let url = mediaResolver.expectedURL(for: clip.mediaRef) else { return }
            sources[clip.mediaRef] = url
        }
        async let audio = Self.sourceAudio(sources)
        let transcripts = try await transcriptSet(for: session)
        let (envelopes, noises) = await audio
        let result = try await Self.roughCut(
            start, transcripts: transcripts.results, envelopes: envelopes, vocalNoises: noises, cutting: cutting
        )
        try Task.checkCancellation()
        guard activeTimelineId == start.timeline.id, timeline == start.timeline else {
            return MediaPanelToast(message: L10n.string("The timeline changed during the rough cut. Run it again."))
        }
        guard result.timeline != start.timeline else {
            return MediaPanelToast(message: L10n.string("Nothing to cut."), kind: .success)
        }
        commit(AgentEdit(actionName: "Rough Cut", timeline: result.timeline))
        let fps = Double(max(start.timeline.fps, 1))
        let seconds = (Double(start.timeline.totalFrames - result.timeline.totalFrames) / fps)
            .formatted(.number.precision(.fractionLength(1)))
        return MediaPanelToast(
            message: L10n.string("Cut \(seconds) s: \(result.removedWords) words and \(result.pausesRemoved) pauses."),
            kind: .success
        )
    }

    @concurrent
    private static func roughCut(
        _ project: AgentProjectState,
        transcripts: [String: TranscriptionResult],
        envelopes: [String: AudioEnvelope],
        vocalNoises: [String: [ClosedRange<Double>]],
        cutting: EditingProfile.Cutting
    ) async throws -> RoughCutResult {
        try RoughCutPlan.cut(project, transcripts: transcripts, envelopes: envelopes, vocalNoises: vocalNoises, cutting: cutting)
    }

    /// Each source's whole-file loudness and vocal noises, decoded once; a source that can't be read is left out.
    @concurrent
    private static func sourceAudio(
        _ sources: [String: URL]
    ) async -> (envelopes: [String: AudioEnvelope], noises: [String: [ClosedRange<Double>]]) {
        var envelopes: [String: AudioEnvelope] = [:]
        var noises: [String: [ClosedRange<Double>]] = [:]
        for (ref, url) in sources.sorted(by: { $0.key < $1.key }) {
            if Task.isCancelled { break }
            async let detected = vocalNoises(in: url, mediaRef: ref)
            do {
                envelopes[ref] = try await AudioEnvelopeExtractor.extract(from: url)
            } catch {
                Log.editor.warning("rough cut loudness failed mediaRef=\(ref): \(error.localizedDescription)")
            }
            noises[ref] = await detected
        }
        return (envelopes, noises)
    }

    @concurrent
    private static func vocalNoises(in url: URL, mediaRef: String) async -> [ClosedRange<Double>]? {
        do {
            return try await VocalNoiseDetector.noises(in: url)
        } catch {
            Log.editor.warning("rough cut vocal noise detection failed mediaRef=\(mediaRef): \(error.localizedDescription)")
            return nil
        }
    }
}
