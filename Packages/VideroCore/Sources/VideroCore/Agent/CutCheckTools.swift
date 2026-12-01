import Foundation

/// A parsed check_cuts request: the audio track to check and its clips by start frame.
public struct CheckCutsRequest: Sendable {
    public let trackIndex: Int
    public let minimumPauseSeconds: Double
    public let clips: [Clip]
    let trackEnd: Int
}

/// check_cuts: loud edit points and pauses left on a cut dialogue track, measured per frame.
public enum CutCheckTools {
    private static let allowedKeys: Set<String> = ["trackIndex", "minimumPauseSeconds"]
    private static let listLimit = 100

    /// `defaultMinimumPause` is the editor's Minimum Pause control.
    public static func request(_ project: AgentProjectState, _ args: [String: Any], defaultMinimumPause: Double) throws -> CheckCutsRequest {
        try validateUnknownKeys(args, allowed: allowedKeys, path: "check_cuts")
        let trackIndex = try audioTrackIndex(project.timeline, args, tool: "check_cuts")
        let minimumPause: Double
        if args["minimumPauseSeconds"] != nil {
            let range = SilenceRemovalSettings.minimumPauseRange
            guard let value = args.double("minimumPauseSeconds"), value.isFinite, range.contains(value) else {
                throw ToolError("check_cuts: minimumPauseSeconds must be a finite number from \(range.lowerBound) through \(range.upperBound).")
            }
            minimumPause = value
        } else {
            minimumPause = defaultMinimumPause
        }
        let clips = project.timeline.tracks[trackIndex].clips.sorted { $0.startFrame < $1.startFrame }
        guard let trackEnd = clips.map(\.endFrame).max(), trackEnd > 0 else {
            throw ToolError("check_cuts: track \(trackIndex) has no clips.")
        }
        return CheckCutsRequest(trackIndex: trackIndex, minimumPauseSeconds: minimumPause, clips: clips, trackEnd: trackEnd)
    }

    /// The report JSON. `loudness` holds ClipLoudness.frames by clip id; a clip without an entry is unmeasured.
    public static func report(_ request: CheckCutsRequest, fps: Int, loudness: [String: (start: Int, frames: [Float])]) throws -> String {
        let trackEnd = request.trackEnd
        var frames = [CutAudit.Frame](repeating: .gap, count: trackEnd)
        var cutFrames: [Int] = []
        var unmeasuredClipIds: [String] = []
        for clip in request.clips where clip.durationFrames > 0 {
            guard let level = loudness[clip.id] else {
                let lo = max(0, clip.startFrame), hi = min(trackEnd, clip.endFrame)
                if lo < hi { for frame in lo..<hi { frames[frame] = .unmeasured } }
                unmeasuredClipIds.append(clip.id)
                continue
            }
            for (offset, value) in level.frames.enumerated() where frames.indices.contains(level.start + offset) {
                frames[level.start + offset] = .level(value)
            }
            if clip.trimStartFrame > 0 { cutFrames.append(clip.startFrame) }
            if clip.trimEndFrame > 0 { cutFrames.append(clip.endFrame) }
        }

        let minimumPauseFrames = max(1, Int((request.minimumPauseSeconds * Double(fps)).rounded()))
        guard let report = CutAudit.audit(frames: frames, cutFrames: cutFrames, minimumPauseFrames: minimumPauseFrames) else {
            let reason = unmeasuredClipIds.count == request.clips.count
                ? "its audio could not be read"
                : "its audio has no level variation"
            throw ToolError("check_cuts: cannot check track \(request.trackIndex) because \(reason).")
        }

        let hasIssues = !report.loudCuts.isEmpty || !report.pauses.isEmpty
        var out: [String: Any] = [
            "status": hasIssues ? "issues" : (unmeasuredClipIds.isEmpty ? "clean" : "incomplete"),
            "trackIndex": request.trackIndex,
            "fps": fps,
            "minimumPauseSeconds": request.minimumPauseSeconds,
            "cutsChecked": Set(cutFrames).count,
            "loudCuts": report.loudCuts.prefix(listLimit).map { ["frame": $0.frame, "side": $0.side.rawValue] },
            "longPauses": report.pauses.prefix(listLimit).map {
                [
                    "startFrame": $0.start,
                    "endFrame": $0.end,
                    "seconds": (Double($0.length) / Double(fps) * 100).rounded() / 100,
                ]
            },
        ]
        if report.loudCuts.count > listLimit { out["totalLoudCuts"] = report.loudCuts.count }
        if report.pauses.count > listLimit { out["totalLongPauses"] = report.pauses.count }
        if !unmeasuredClipIds.isEmpty { out["unmeasuredClipIds"] = unmeasuredClipIds }
        return agentJSONString(out) ?? "{}"
    }

    /// The audio track `args.trackIndex` names, or the first audio track with clips when omitted.
    static func audioTrackIndex(_ timeline: Timeline, _ args: [String: Any], tool: String) throws -> Int {
        let tracks = timeline.tracks
        guard let raw = args["trackIndex"] else {
            guard let index = tracks.firstIndex(where: { $0.type == .audio && !$0.clips.isEmpty }) else {
                throw ToolError("\(tool): the timeline has no audio clips.")
            }
            return index
        }
        guard let index = exactJSONInt(raw) else {
            throw ToolError("\(tool): trackIndex must be an integer.")
        }
        guard tracks.indices.contains(index) else {
            throw ToolError("\(tool): trackIndex \(index) is out of range (valid range: 0..\(tracks.count - 1)).")
        }
        guard tracks[index].type == .audio else {
            throw ToolError("\(tool): track \(index) is not an audio track. Pass the dialogue audio track's index from get_timeline.")
        }
        return index
    }
}
