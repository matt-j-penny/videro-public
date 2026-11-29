import Foundation

extension ToolExecutor {

    private static let removeSilenceAllowedKeys: Set<String> = ["clipIds", "minimumPauseSeconds", "speechPaddingSeconds"]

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
        let fps = Double(editor.timeline.fps)
        guard fps > 0, clip.durationFrames > 0,
              let url = editor.mediaResolver.resolveURL(for: clip.mediaRef) else { return nil }
        let sourceStart = max(0, Double(clip.trimStartFrame) / fps)
        let sourceEnd = sourceStart + Double(clip.durationFrames) * clip.speed / fps
        guard sourceEnd > sourceStart,
              let envelope = try? await AudioEnvelopeExtractor.extract(from: url, range: sourceStart...sourceEnd),
              !envelope.samples.isEmpty else { return nil }
        let hopsPerFrame = clip.speed / fps / envelope.hopSeconds
        let frames = (0..<clip.durationFrames).map { frame -> Float in
            let lo = min(envelope.samples.count - 1, Int(Double(frame) * hopsPerFrame))
            let hi = min(envelope.samples.count, max(lo + 1, Int(Double(frame + 1) * hopsPerFrame)))
            return envelope.samples[lo..<hi].max() ?? 0
        }
        return (clip.startFrame, frames)
    }

    func removeSilence(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        let settings = try Self.parseSilenceRemovalSettings(
            args,
            defaults: editor.silenceRemovalSettings
        )
        let clipIds: [String]?
        if let rawClipIds = args["clipIds"] {
            guard let values = rawClipIds as? [Any], !values.isEmpty else {
                throw ToolError("remove_silence: clipIds must be a non-empty array of clip IDs.")
            }
            var seen = Set<String>()
            clipIds = try values.enumerated().compactMap { index, raw in
                guard let value = raw as? String,
                      !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw ToolError("remove_silence: clipIds[\(index)] must be a non-empty string.")
                }
                guard editor.findClip(id: value) != nil else {
                    throw ToolError("Clip not found: \(value)")
                }
                return seen.insert(value).inserted ? value : nil
            }
        } else {
            clipIds = nil
        }
        let snapshot = timelineSnapshot(editor)
        let result: (sections: Int, removedFrames: Int, refusal: String?)?
        do {
            result = try editor.undo.perform("Remove Silence (Agent)") {
                if let clipIds {
                    try editor.removeDeadAir(clipIds: clipIds, settings: settings)
                } else {
                    editor.removeAllDeadAir(settings: settings)
                }
            }
        } catch let error as DeadAirSelectionError {
            throw ToolError("remove_silence: \(error.message)")
        }
        guard let result else {
            let scope = clipIds == nil ? "on the timeline" : "in the selected clips"
            throw ToolError("No dead air \(scope). Speech analysis may still be running, or the audio has no quiet non-speech sections.")
        }
        if let refusal = result.refusal, result.sections == 0 {
            throw ToolError("Ripple delete refused: \(refusal)")
        }
        var notes: [String] = []
        if let refusal = result.refusal {
            notes.append("A later track refused: \(refusal). Earlier tracks were already edited.")
        }
        var extra: [String: Any] = [
            "sectionsRemoved": result.sections,
            "removedFrames": result.removedFrames,
            "minimumPauseSeconds": settings.minimumPauseSeconds,
            "speechPaddingSeconds": settings.speechPaddingSeconds,
        ]
        if let clipIds { extra["clipIds"] = clipIds }
        return mutationResult(
            editor, since: snapshot,
            extra: extra,
            notes: notes
        )
    }

    static func parseSilenceRemovalSettings(
        _ args: [String: Any],
        defaults: SilenceRemovalSettings
    ) throws -> SilenceRemovalSettings {
        try validateUnknownKeys(args, allowed: removeSilenceAllowedKeys, path: "remove_silence")

        func value(
            _ key: String,
            fallback: Double,
            range: ClosedRange<Double>
        ) throws -> Double {
            guard args[key] != nil else { return fallback }
            guard let value = args.double(key), value.isFinite, range.contains(value) else {
                throw ToolError(
                    "remove_silence: \(key) must be a finite number from "
                    + "\(range.lowerBound) through \(range.upperBound)."
                )
            }
            return value
        }

        let minimumPause = try value(
            "minimumPauseSeconds",
            fallback: defaults.minimumPauseSeconds,
            range: SilenceRemovalSettings.minimumPauseRange
        )
        let speechPadding = try value(
            "speechPaddingSeconds",
            fallback: defaults.speechPaddingSeconds,
            range: SilenceRemovalSettings.speechPaddingRange
        )
        guard let settings = SilenceRemovalSettings(
            minimumPauseSeconds: minimumPause,
            speechPaddingSeconds: speechPadding
        ) else {
            throw ToolError("remove_silence: invalid silence-removal settings.")
        }
        return settings
    }
}
