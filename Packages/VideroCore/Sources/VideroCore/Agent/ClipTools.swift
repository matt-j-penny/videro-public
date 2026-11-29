import Foundation

/// split_clips, remove_clips, move_clips and ripple_delete_ranges.
public enum ClipTools {
    private struct SplitClipsInput: DecodableToolArgs {
        let splits: [Split]?
        let trackIndex: Int?
        let frames: [Int]?
        static let allowedKeys: Set<String> = ["splits", "trackIndex", "frames"]

        struct Split: DecodableToolArgs {
            let clipId: String
            let atFrame: Int
            static let allowedKeys: Set<String> = ["clipId", "atFrame"]
        }
    }

    private struct MoveClipsInput: DecodableToolArgs {
        let moves: [Move]
        static let allowedKeys: Set<String> = ["moves"]

        struct Move: DecodableToolArgs {
            let clipId: String
            let toTrack: Int?
            let toFrame: Int?
            static let allowedKeys: Set<String> = ["clipId", "toTrack", "toFrame"]
        }
    }

    private struct RippleDeleteRangesInput: DecodableToolArgs {
        let clipId: String?
        let trackIndex: Int?
        let ranges: [[Double]]
        let units: String?
        let ignoreSyncLockedTracks: [Int]?
        static let allowedKeys: Set<String> = ["clipId", "trackIndex", "ranges", "units", "ignoreSyncLockedTracks"]
    }

    private struct ParsedMove {
        let clipId: String
        let destTrackId: String?
        let toFrame: Int?
    }

    public static func splitClips(_ project: AgentProjectState, _ args: [String: Any]) throws -> AgentEdit {
        let timeline = project.timeline
        let input: SplitClipsInput = try decodeToolArgs(args, path: "split_clips")
        let hasSplits = !(input.splits ?? []).isEmpty
        let hasTrack = input.trackIndex != nil || !(input.frames ?? []).isEmpty
        guard hasSplits != hasTrack else {
            throw ToolError("Provide exactly one of 'splits' (an array of {clipId, atFrame}) or 'trackIndex'+'frames' (project frames to cut on one track).")
        }

        var points: [(trackIndex: Int, atFrame: Int)] = []
        var seen: Set<String> = []

        func addCut(trackIndex: Int, atFrame: Int, clip: Clip) throws {
            guard atFrame > clip.startFrame && atFrame < clip.endFrame else {
                throw ToolError("Frame \(atFrame) is outside clip \(clip.id) range (\(clip.startFrame)..\(clip.endFrame))")
            }
            let key = "\(trackIndex):\(atFrame)"
            guard seen.insert(key).inserted else { return }
            points.append((trackIndex, atFrame))
        }

        if hasSplits {
            for s in input.splits ?? [] {
                guard let loc = timeline.location(ofClip: s.clipId) else { throw ToolError("Clip not found: \(s.clipId)") }
                try addCut(trackIndex: loc.trackIndex, atFrame: s.atFrame, clip: timeline.tracks[loc.trackIndex].clips[loc.clipIndex])
            }
        } else {
            guard let trackIndex = input.trackIndex, timeline.tracks.indices.contains(trackIndex) else {
                throw ToolError("trackIndex is required and must be in 0..\(timeline.tracks.count - 1)")
            }
            guard let frames = input.frames, !frames.isEmpty else {
                throw ToolError("'frames' must be a non-empty array of project frames")
            }
            let track = timeline.tracks[trackIndex]
            for f in frames {
                guard let clip = track.clips.first(where: { f > $0.startFrame && f < $0.endFrame }) else {
                    throw ToolError("Frame \(f) is not strictly inside any clip on track \(trackIndex)")
                }
                try addCut(trackIndex: trackIndex, atFrame: f, clip: clip)
            }
        }

        guard !points.isEmpty else { throw ToolError("No valid split points") }
        var next = timeline
        _ = next.splitClips(at: points)
        return AgentEdit(actionName: points.count == 1 ? "Split Clip (Agent)" : "Split Clips (Agent)", timeline: next)
    }

    public static func removeClips(_ project: AgentProjectState, _ args: [String: Any]) throws -> AgentEdit {
        try validateUnknownKeys(args, allowed: ["clipIds"], path: "remove_clips")
        let clipIds = args.stringArray("clipIds")
        guard !clipIds.isEmpty else { throw ToolError("Missing or empty 'clipIds' array") }
        for id in clipIds {
            guard project.timeline.location(ofClip: id) != nil else { throw ToolError("Clip not found: \(id)") }
        }
        var next = project.timeline
        next.removeClips(ids: next.expandingToLinkGroups(Set(clipIds)))
        return AgentEdit(actionName: clipIds.count == 1 ? "Remove Clip (Agent)" : "Remove Clips (Agent)", timeline: next)
    }

    public static func moveClips(_ project: AgentProjectState, _ args: [String: Any]) throws -> AgentEdit {
        let timeline = project.timeline
        let input: MoveClipsInput = try decodeToolArgs(args, path: "move_clips")
        guard !input.moves.isEmpty else { throw ToolError("Missing or empty 'moves' array") }
        if let raws = args["moves"] as? [Any] {
            for (idx, raw) in raws.enumerated() {
                if let d = raw as? [String: Any] {
                    try validateUnknownKeys(d, allowed: MoveClipsInput.Move.allowedKeys, path: "moves[\(idx)]")
                }
            }
        }

        var parsed: [ParsedMove] = []
        for (idx, m) in input.moves.enumerated() {
            let path = "moves[\(idx)]"
            guard m.toTrack != nil || m.toFrame != nil else {
                throw ToolError("\(path): at least one of 'toTrack' or 'toFrame' is required")
            }
            guard let loc = timeline.location(ofClip: m.clipId) else {
                throw ToolError("\(path): clip not found: \(m.clipId)")
            }
            var destTrackId: String?
            if let ti = m.toTrack {
                guard timeline.tracks.indices.contains(ti) else {
                    throw ToolError("\(path): toTrack \(ti) out of range (0..\(timeline.tracks.count - 1))")
                }
                let srcType = timeline.tracks[loc.trackIndex].type
                let destType = timeline.tracks[ti].type
                guard destType.isCompatible(with: srcType) else {
                    throw ToolError("\(path): toTrack \(ti) (\(destType.rawValue)) is incompatible with clip's \(srcType.rawValue) source track")
                }
                destTrackId = timeline.tracks[ti].id
            }
            if let f = m.toFrame, f < 0 {
                throw ToolError("\(path): toFrame must be >= 0 (got \(f))")
            }
            parsed.append(ParsedMove(clipId: m.clipId, destTrackId: destTrackId, toFrame: m.toFrame))
        }

        var seen = Set(parsed.map(\.clipId))
        var allMoves = parsed
        for p in parsed {
            guard let toFrame = p.toFrame else { continue }
            for pm in timeline.partnerMoves(forMoveOf: p.clipId, toFrame: toFrame) where !seen.contains(pm.clipId) {
                allMoves.append(ParsedMove(clipId: pm.clipId, destTrackId: nil, toFrame: pm.toFrame))
                seen.insert(pm.clipId)
            }
        }

        var moves: [(clipId: String, toTrack: Int, toFrame: Int)] = []
        for m in allMoves {
            guard let loc = timeline.location(ofClip: m.clipId) else { continue }
            let toTrack = m.destTrackId.flatMap { id in timeline.tracks.firstIndex { $0.id == id } } ?? loc.trackIndex
            moves.append((clipId: m.clipId, toTrack: toTrack, toFrame: m.toFrame ?? timeline.tracks[loc.trackIndex].clips[loc.clipIndex].startFrame))
        }
        let resolved = timeline.resolvedMoves(moves)
        if let reason = timeline.multicamMoveViolation(moves: resolved, groups: project.multicamGroups) {
            throw ToolError(reason)
        }
        var next = timeline
        next.applyMoves(resolved)
        return AgentEdit(
            actionName: parsed.count == 1 ? "Move Clip (Agent)" : "Move Clips (Agent)",
            timeline: next,
            touched: allMoves.map(\.clipId)
        )
    }

    public static func rippleDeleteRanges(_ project: AgentProjectState, _ args: [String: Any]) throws -> AgentEdit {
        let timeline = project.timeline
        let input: RippleDeleteRangesInput = try decodeToolArgs(args, path: "ripple_delete_ranges")
        guard !input.ranges.isEmpty else { throw ToolError("Missing or empty 'ranges' array") }
        let units = input.units ?? "frames"
        guard units == "seconds" || units == "frames" else {
            throw ToolError("units must be 'seconds' or 'frames' (got '\(units)')")
        }
        guard (input.clipId != nil) != (input.trackIndex != nil) else {
            throw ToolError("Provide exactly one of 'clipId' (cut within a single clip; allows 'seconds') or 'trackIndex' (cut project-frame ranges spanning a whole track in one call).")
        }
        let fps = timeline.fps

        for (i, r) in input.ranges.enumerated() {
            guard r.count == 2 else {
                throw ToolError("ranges[\(i)]: expected [start, end] (got \(r.count) element\(r.count == 1 ? "" : "s"))")
            }
            guard r[1] > r[0] else {
                throw ToolError("ranges[\(i)]: end (\(r[1])) must be greater than start (\(r[0]))")
            }
        }

        var frameRanges: [FrameRange] = []
        var dropped = 0
        let resolvedTrackIndex: Int

        if let clipId = input.clipId {
            guard let loc = timeline.location(ofClip: clipId) else { throw ToolError("Clip not found: \(clipId)") }
            let clip = timeline.tracks[loc.trackIndex].clips[loc.clipIndex]
            // 'frames' are project frames as-is; 'seconds' are source seconds → map through trim/speed/position.
            func toFrame(_ v: Double) -> Double {
                units == "frames"
                    ? v
                    : Double(clip.startFrame) + (v * Double(fps) - Double(clip.trimStartFrame)) / max(clip.speed, 0.0001)
            }
            for r in input.ranges {
                let s = clampInt(toFrame(r[0]), min: clip.startFrame, max: clip.endFrame)
                let e = clampInt(toFrame(r[1]), min: clip.startFrame, max: clip.endFrame)
                if e > s { frameRanges.append(FrameRange(start: s, end: e)) } else { dropped += 1 }
            }
            guard !frameRanges.isEmpty else {
                throw ToolError("No ranges fall within clip \(clipId) (frames \(clip.startFrame)..\(clip.endFrame)). In '\(units)' units, ranges must overlap the clip's visible span.")
            }
            resolvedTrackIndex = loc.trackIndex
        } else {
            let trackIndex = input.trackIndex!
            guard units == "frames" else {
                throw ToolError("units 'seconds' requires a clipId for source-media mapping; with trackIndex, ranges are project frames.")
            }
            guard timeline.tracks.indices.contains(trackIndex) else {
                throw ToolError("Track index out of range: \(trackIndex)")
            }
            for r in input.ranges {
                let s = clampInt(r[0], min: 0, max: timeline.totalFrames)
                let e = clampInt(r[1], min: 0, max: timeline.totalFrames)
                if e > s { frameRanges.append(FrameRange(start: s, end: e)) } else { dropped += 1 }
            }
            guard !frameRanges.isEmpty else {
                throw ToolError("No valid project-frame ranges to delete on track \(trackIndex).")
            }
            resolvedTrackIndex = trackIndex
        }

        var next = timeline
        let outcome = next.rippleDeleteRanges(
            onTrack: resolvedTrackIndex,
            ranges: frameRanges,
            ignoringSyncLockOf: Set(input.ignoreSyncLockedTracks ?? []),
            ripplingMarkers: project.ripplesMarkers,
            multicamGroups: project.multicamGroups
        )
        switch outcome {
        case .refused(let reason):
            throw ToolError(reason)
        case .ok(let report):
            var extra: [String: Any] = ["removedFrames": report.removedFrames]
            if dropped > 0 { extra["rangesIgnored"] = dropped }
            return AgentEdit(
                actionName: "Ripple Delete (Agent)",
                timeline: next,
                touched: report.resultingFragments.map(\.clipId),
                extra: extra
            )
        }
    }
}
