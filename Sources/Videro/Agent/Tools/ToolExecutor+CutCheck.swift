import Foundation

extension ToolExecutor {
    func checkCuts(_ editor: EditorViewModel, _ args: [String: Any]) async throws -> ToolResult {
        let request = try CutCheckTools.request(
            editor.agentProjectState, args, defaultMinimumPause: editor.silenceRemovalSettings.minimumPauseSeconds
        )
        let fps = editor.timeline.fps
        let loudness = try await measuredLoudness(editor, trackIndex: request.trackIndex, clips: request.clips, tool: "check_cuts")
        return .ok(try await Self.cutCheckReport(request, fps: fps, loudness: loudness))
    }

    /// Tightens the track from its waveform, then checks the result for cuts in loud audio.
    func tightenCuts(_ editor: EditorViewModel, _ args: [String: Any]) async throws -> ToolResult {
        let cutting = EditingProfileStore.shared.activeProfile?.cutting
        let request = try TightenCutsTools.request(
            editor.agentProjectState,
            args,
            defaults: cutting?.handles ?? .default,
            defaultMinimumPause: cutting?.minimumPauseSeconds ?? editor.silenceRemovalSettings.minimumPauseSeconds
        )
        let measured = try await measuredLoudness(editor, trackIndex: request.trackIndex, clips: request.clips, tool: "tighten_cuts")
        let noises = await vocalNoises(editor, clips: request.clips)
        let silenced = VocalNoise.silencing(measured, clips: request.clips, fps: editor.timeline.fps, noises: noises.byMedia)
        try Task.checkCancellation()
        guard editor.timeline.tracks.indices.contains(request.trackIndex),
              editor.timeline.tracks[request.trackIndex].clips.sorted(by: { $0.startFrame < $1.startFrame }) == request.clips else {
            throw ToolError("tighten_cuts: the track changed while its audio was measured. Run tighten_cuts again.")
        }
        let receipt: String
        do {
            switch try TightenCutsTools.tighten(editor.agentProjectState, request, loudness: silenced.loudness) {
            case .unchanged(let json): receipt = json
            case .edited(let edit):
                receipt = Self.text(of: apply(edit, to: editor))
            }
        } catch let error as ToolError {
            if let notice = error.notice { editor.refuseRipple(reason: notice) }
            throw error
        }
        guard var combined = Self.jsonObject(receipt) else { return .ok(receipt) }
        combined["vocalNoisesFound"] = silenced.found
        if !noises.unchecked.isEmpty { combined["vocalNoisesUncheckedMediaRefs"] = noises.unchecked }
        do {
            let check = try await checkCuts(editor, ["trackIndex": request.trackIndex, "minimumPauseSeconds": request.minimumPauseSeconds])
            combined["check"] = Self.jsonObject(Self.text(of: check))
        } catch {
            combined["checkError"] = (error as? ToolError)?.message ?? error.localizedDescription
        }
        return .ok(agentJSONString(combined) ?? receipt)
    }

    /// Coughs, throat clears and sneezes in each source the clips play; a source that cannot be analyzed is reported, not fatal.
    private func vocalNoises(_ editor: EditorViewModel, clips: [Clip]) async -> (byMedia: [String: [ClosedRange<Double>]], unchecked: [String]) {
        var byMedia: [String: [ClosedRange<Double>]] = [:]
        var unchecked: [String] = []
        for ref in Set(clips.filter { $0.multicamGroupId == nil }.map(\.mediaRef)).sorted() {
            guard let url = editor.mediaResolver.resolveURL(for: ref) else { unchecked.append(ref); continue }
            do {
                byMedia[ref] = try await VocalNoiseDetector.noises(in: url)
            } catch {
                Log.agent.warning("vocal noise detection failed mediaRef=\(ref): \(error.localizedDescription)")
                unchecked.append(ref)
            }
        }
        return (byMedia, unchecked)
    }

    private static func text(of result: ToolResult) -> String {
        guard case .text(let text)? = result.content.first else { return "{}" }
        return text
    }

    private static func jsonObject(_ json: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
    }

    /// Per-frame loudness of each clip, refusing if the track changed while it was measured.
    private func measuredLoudness(
        _ editor: EditorViewModel, trackIndex: Int, clips: [Clip], tool: String
    ) async throws -> [String: (start: Int, frames: [Float])] {
        let timelineId = editor.activeTimelineId
        var loudness: [String: (start: Int, frames: [Float])] = [:]
        for clip in clips where clip.durationFrames > 0 {
            try Task.checkCancellation()
            loudness[clip.id] = await frameLoudness(editor, clipId: clip.id)
        }
        try Task.checkCancellation()
        guard editor.activeTimelineId == timelineId,
              editor.timeline.tracks.indices.contains(trackIndex),
              editor.timeline.tracks[trackIndex].clips.sorted(by: { $0.startFrame < $1.startFrame }) == clips else {
            throw ToolError("\(tool): the track changed while its audio was measured. Run \(tool) again.")
        }
        return loudness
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
