import Foundation

extension ToolExecutor {
    private static let checkCutsAllowedKeys: Set<String> = ["trackIndex", "minimumPauseSeconds"]
    private static let checkCutsListLimit = 100

    func checkCuts(_ editor: EditorViewModel, _ args: [String: Any]) async throws -> ToolResult {
        try validateUnknownKeys(args, allowed: Self.checkCutsAllowedKeys, path: "check_cuts")
        let trackIndex = try checkCutsTrackIndex(editor, args)
        let minimumPause: Double
        if args["minimumPauseSeconds"] != nil {
            let range = SilenceRemovalSettings.minimumPauseRange
            guard let value = args.double("minimumPauseSeconds"), value.isFinite, range.contains(value) else {
                throw ToolError("check_cuts: minimumPauseSeconds must be a finite number from \(range.lowerBound) through \(range.upperBound).")
            }
            minimumPause = value
        } else {
            minimumPause = editor.silenceRemovalSettings.minimumPauseSeconds
        }

        let fps = editor.timeline.fps
        let timelineId = editor.activeTimelineId
        let clips = editor.timeline.tracks[trackIndex].clips.sorted { $0.startFrame < $1.startFrame }
        guard let trackEnd = clips.map(\.endFrame).max(), trackEnd > 0 else {
            throw ToolError("check_cuts: track \(trackIndex) has no clips.")
        }

        var frames = [CutAudit.Frame](repeating: .gap, count: trackEnd)
        var cutFrames: [Int] = []
        var unmeasuredClipIds: [String] = []
        for clip in clips where clip.durationFrames > 0 {
            try Task.checkCancellation()
            guard let loudness = await frameLoudness(editor, clipId: clip.id) else {
                for frame in max(0, clip.startFrame)..<min(trackEnd, clip.endFrame) { frames[frame] = .unmeasured }
                unmeasuredClipIds.append(clip.id)
                continue
            }
            for (offset, level) in loudness.frames.enumerated() where frames.indices.contains(loudness.start + offset) {
                frames[loudness.start + offset] = .level(level)
            }
            if clip.trimStartFrame > 0 { cutFrames.append(clip.startFrame) }
            if clip.trimEndFrame > 0 { cutFrames.append(clip.endFrame) }
        }
        try Task.checkCancellation()
        guard editor.activeTimelineId == timelineId,
              editor.timeline.tracks.indices.contains(trackIndex),
              editor.timeline.tracks[trackIndex].clips.sorted(by: { $0.startFrame < $1.startFrame }) == clips else {
            throw ToolError("check_cuts: the track changed while its audio was measured. Run check_cuts again.")
        }

        let minimumPauseFrames = max(1, Int((minimumPause * Double(fps)).rounded()))
        guard let report = await Self.runCutAudit(
            frames: frames, cutFrames: cutFrames, minimumPauseFrames: minimumPauseFrames
        ) else {
            let reason = unmeasuredClipIds.count == clips.count
                ? "its audio could not be read"
                : "its audio has no level variation"
            throw ToolError("check_cuts: cannot check track \(trackIndex) because \(reason).")
        }

        let limit = Self.checkCutsListLimit
        let hasIssues = !report.loudCuts.isEmpty || !report.pauses.isEmpty
        var out: [String: Any] = [
            "status": hasIssues ? "issues" : (unmeasuredClipIds.isEmpty ? "clean" : "incomplete"),
            "trackIndex": trackIndex,
            "fps": fps,
            "minimumPauseSeconds": minimumPause,
            "cutsChecked": Set(cutFrames).count,
            "loudCuts": report.loudCuts.prefix(limit).map { ["frame": $0.frame, "side": $0.side.rawValue] },
            "longPauses": report.pauses.prefix(limit).map {
                [
                    "startFrame": $0.start,
                    "endFrame": $0.end,
                    "seconds": (Double($0.length) / Double(fps) * 100).rounded() / 100,
                ]
            },
        ]
        if report.loudCuts.count > limit { out["totalLoudCuts"] = report.loudCuts.count }
        if report.pauses.count > limit { out["totalLongPauses"] = report.pauses.count }
        if !unmeasuredClipIds.isEmpty { out["unmeasuredClipIds"] = unmeasuredClipIds }
        return .ok(Self.jsonString(out) ?? "{}")
    }

    private func checkCutsTrackIndex(_ editor: EditorViewModel, _ args: [String: Any]) throws -> Int {
        let tracks = editor.timeline.tracks
        guard let raw = args["trackIndex"] else {
            guard let index = tracks.firstIndex(where: { $0.type == .audio && !$0.clips.isEmpty }) else {
                throw ToolError("check_cuts: the timeline has no audio clips.")
            }
            return index
        }
        guard let index = exactJSONInt(raw) else {
            throw ToolError("check_cuts: trackIndex must be an integer.")
        }
        guard tracks.indices.contains(index) else {
            throw ToolError("check_cuts: trackIndex \(index) is out of range (valid range: 0..\(tracks.count - 1)).")
        }
        guard tracks[index].type == .audio else {
            throw ToolError("check_cuts: track \(index) is not an audio track. Pass the dialogue audio track's index from get_timeline.")
        }
        return index
    }

    @concurrent
    private static func runCutAudit(
        frames: [CutAudit.Frame],
        cutFrames: [Int],
        minimumPauseFrames: Int
    ) async -> CutAudit.Report? {
        CutAudit.audit(frames: frames, cutFrames: cutFrames, minimumPauseFrames: minimumPauseFrames)
    }
}
