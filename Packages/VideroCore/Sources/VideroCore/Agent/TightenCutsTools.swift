import Foundation

/// A parsed tighten_cuts request: the dialogue track and the quiet to keep at each edit point.
public struct TightenCutsRequest: Sendable {
    public let trackIndex: Int
    public let handles: CutHandles
    public let minimumPauseSeconds: Double
    public let clips: [Clip]
}

public enum TightenCutsOutcome {
    /// Nothing to trim; the receipt JSON.
    case unchanged(String)
    case edited(AgentEdit)
}

/// tighten_cuts: removes long pauses and trims every edit point on a dialogue track to its handles, measured per frame.
public enum TightenCutsTools {
    private static let allowedKeys: Set<String> = ["trackIndex", "handleFrames", "minimumPauseSeconds"]
    private static let scrapMaximumSeconds = 1.0

    /// `defaults` and `defaultMinimumPause` come from the editing profile; `handleFrames` overrides both sides.
    public static func request(
        _ project: AgentProjectState,
        _ args: [String: Any],
        defaults: CutHandles = .default,
        defaultMinimumPause: Double = SilenceRemovalSettings.default.minimumPauseSeconds
    ) throws -> TightenCutsRequest {
        try validateUnknownKeys(args, allowed: allowedKeys, path: "tighten_cuts")
        let trackIndex = try CutCheckTools.audioTrackIndex(project.timeline, args, tool: "tighten_cuts")
        var handles = defaults
        if let raw = args["handleFrames"] {
            let range = CutHandles.range
            guard let value = exactJSONInt(raw), range.contains(value) else {
                throw ToolError("tighten_cuts: handleFrames must be an integer from \(range.lowerBound) through \(range.upperBound).")
            }
            handles = CutHandles(before: value, after: value)
        }
        var minimumPause = defaultMinimumPause
        if args["minimumPauseSeconds"] != nil {
            let range = SilenceRemovalSettings.minimumPauseRange
            guard let value = args.double("minimumPauseSeconds"), value.isFinite, range.contains(value) else {
                throw ToolError("tighten_cuts: minimumPauseSeconds must be a finite number from \(range.lowerBound) through \(range.upperBound).")
            }
            minimumPause = value
        }
        let clips = project.timeline.tracks[trackIndex].clips.sorted { $0.startFrame < $1.startFrame }
        guard clips.contains(where: { $0.durationFrames > 0 }) else {
            throw ToolError("tighten_cuts: track \(trackIndex) has no clips.")
        }
        return TightenCutsRequest(trackIndex: trackIndex, handles: handles, minimumPauseSeconds: minimumPause, clips: clips)
    }

    /// `loudness` holds ClipLoudness.frames by clip id; a clip without an entry is left as it is.
    public static func tighten(
        _ project: AgentProjectState,
        _ request: TightenCutsRequest,
        loudness: [String: (start: Int, frames: [Float])]
    ) throws -> TightenCutsOutcome {
        let fps = project.timeline.fps
        guard let plan = CutTightening.plan(
            clips: request.clips,
            loudness: loudness,
            handles: request.handles,
            minimumPauseFrames: max(1, Int((request.minimumPauseSeconds * Double(fps)).rounded())),
            scrapMaximumFrames: Int((scrapMaximumSeconds * Double(fps)).rounded())
        ) else {
            let reason = loudness.isEmpty ? "its audio could not be read" : "its audio has no level variation"
            throw ToolError("tighten_cuts: cannot measure track \(request.trackIndex) because \(reason).")
        }
        let unmeasured = request.clips.filter { $0.durationFrames > 0 && loudness[$0.id] == nil }.map(\.id)
        var extra: [String: Any] = [
            "trackIndex": request.trackIndex,
            "handleBeforeFrames": request.handles.before,
            "handleAfterFrames": request.handles.after,
            "minimumPauseSeconds": request.minimumPauseSeconds,
            "pausesRemoved": plan.pausesRemoved,
            "edgesTrimmed": plan.edgesTrimmed,
            "scrapsRemoved": plan.scrapClipIds.count,
        ]
        if !plan.scrapClipIds.isEmpty { extra["scrapClipIds"] = plan.scrapClipIds }
        if !unmeasured.isEmpty { extra["unmeasuredClipIds"] = unmeasured }

        guard !plan.ranges.isEmpty else {
            extra["changed"] = false
            extra["removedFrames"] = 0
            return .unchanged(agentJSONString(extra) ?? "{}")
        }
        var next = project.timeline
        let outcome = next.rippleDeleteRanges(
            onTrack: request.trackIndex,
            ranges: plan.ranges,
            ripplingMarkers: project.ripplesMarkers,
            multicamGroups: project.multicamGroups
        )
        guard case .ok(let report) = outcome else {
            if case .refused(let reason) = outcome { throw ToolError("Ripple delete refused: \(reason)", notice: reason) }
            throw ToolError("Ripple delete refused.")
        }
        extra["removedFrames"] = report.removedFrames
        var notes: [String] = []
        if request.clips.contains(where: { $0.multicamGroupId != nil }) {
            notes.append("Pauses inside multicam clips were left, because another mic may be speaking there.")
        }
        if !unmeasured.isEmpty { notes.append("Some clips' audio could not be read; their edges were left as they were.") }
        return .edited(AgentEdit(actionName: "Tighten Cuts (Agent)", timeline: next, extra: extra, notes: notes))
    }
}
