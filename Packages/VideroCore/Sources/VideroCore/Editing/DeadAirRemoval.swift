import Foundation

public struct DeadAirSelectionError: Error, Equatable, Sendable {
    public let message: String
}

/// Dead-air removal: maps a clip's removable VAD cells onto timeline ranges and ripple-deletes them per track.
/// `removableMask` gives a clip's removable cells (DeadAirMaskResolver.removableMask) or nil while unknown.
public enum DeadAirRemoval {
    public struct Result {
        public let timeline: Timeline
        public let sections: Int
        public let removedFrames: Int
        public let refusal: String?
    }

    /// The clip's dead air in source frames, clipped to its visible span.
    public static func sourceRanges(
        for clip: Clip,
        fps: Int,
        settings: SilenceRemovalSettings,
        removableMask: (Clip) throws -> [Bool]?
    ) rethrows -> [Range<Double>] {
        guard let mask = try removableMask(clip), !mask.isEmpty else { return [] }
        let visibleStart = Double(clip.trimStartFrame)
        let visibleEnd = Double(clip.trimStartFrame + clip.sourceFramesConsumed)
        return SilenceRemovalPlanner.visibleRemovableRanges(
            from: mask,
            visibleSourceRange: visibleStart..<visibleEnd,
            framesPerSecond: fps,
            settings: settings
        )
    }

    /// The clip's dead air as timeline ranges.
    public static func ranges(
        for clip: Clip,
        fps: Int,
        settings: SilenceRemovalSettings,
        removableMask: (Clip) throws -> [Bool]?
    ) rethrows -> [FrameRange] {
        try sourceRanges(for: clip, fps: fps, settings: settings, removableMask: removableMask).compactMap {
            timelineRange(clip: clip, sourceStart: $0.lowerBound, sourceEnd: $0.upperBound)
        }
    }

    /// Dead air grouped by audio track; each track ripples its own spans.
    public static func allDeadAir(
        in timeline: Timeline,
        settings: SilenceRemovalSettings,
        removableMask: (Clip) throws -> [Bool]?
    ) rethrows -> [(trackIndex: Int, ranges: [FrameRange])] {
        var out: [(Int, [FrameRange])] = []
        for (ti, track) in timeline.tracks.enumerated() where track.type == .audio {
            let ranges = RippleEngine.mergeRanges(try track.clips.flatMap {
                try Self.ranges(for: $0, fps: timeline.fps, settings: settings, removableMask: removableMask)
            })
            if !ranges.isEmpty { out.append((ti, ranges)) }
        }
        return out
    }

    /// Ripples every dead-air span within the clips on one track or in one linked A/V unit. Nil when there is none.
    public static func remove(
        clipIds: [String],
        from timeline: Timeline,
        settings: SilenceRemovalSettings,
        ripplingMarkers: Bool,
        multicamGroups: [MulticamSource],
        removableMask: (Clip) throws -> [Bool]?
    ) throws -> Result? {
        let targets = clipIds.compactMap { id -> (trackIndex: Int, clip: Clip)? in
            guard let loc = timeline.location(ofClip: id) else { return nil }
            return (loc.trackIndex, timeline.tracks[loc.trackIndex].clips[loc.clipIndex])
        }
        guard targets.count == clipIds.count, !targets.isEmpty else {
            throw DeadAirSelectionError(message: "Selected clips could not be resolved.")
        }
        let audioTargets = targets.filter { $0.clip.mediaType == .audio }
        guard !audioTargets.isEmpty else {
            throw DeadAirSelectionError(message: "Selected clips must include at least one audio clip.")
        }
        if Set(targets.map(\.trackIndex)).count > 1 {
            let linkGroups = targets.compactMap { $0.clip.linkGroupId }
            guard linkGroups.count == targets.count, Set(linkGroups).count == 1 else {
                throw DeadAirSelectionError(message: "Selected clips must share one track or belong to one linked A/V unit.")
            }
        }
        let audioTrackIndices = Set(audioTargets.map(\.trackIndex))
        guard audioTrackIndices.count == 1, let anchorTrackIndex = audioTrackIndices.first else {
            throw DeadAirSelectionError(message: "Selected audio clips must come from one track.")
        }

        let ranges = RippleEngine.mergeRanges(try audioTargets.flatMap {
            try Self.ranges(for: $0.clip, fps: timeline.fps, settings: settings, removableMask: removableMask)
        })
        guard !ranges.isEmpty else { return nil }
        var next = timeline
        switch next.rippleDeleteRanges(onTrack: anchorTrackIndex, ranges: ranges, ripplingMarkers: ripplingMarkers, multicamGroups: multicamGroups) {
        case .ok(let report):
            return Result(timeline: next, sections: ranges.count, removedFrames: report.removedFrames, refusal: nil)
        case .refused(let reason):
            return Result(timeline: timeline, sections: 0, removedFrames: 0, refusal: reason)
        }
    }

    /// Ripples dead air track by track, re-reading ranges between passes. Stops at the first track that refuses.
    public static func removeAll(
        from timeline: Timeline,
        settings: SilenceRemovalSettings,
        ripplingMarkers: Bool,
        multicamGroups: [MulticamSource],
        removableMask: (Clip) throws -> [Bool]?
    ) rethrows -> Result? {
        var next = timeline
        var sections = 0
        var removedFrames = 0
        var refusal: String?
        for _ in timeline.tracks.indices {
            guard let pass = try allDeadAir(in: next, settings: settings, removableMask: removableMask).first else { break }
            var edited = next
            switch edited.rippleDeleteRanges(onTrack: pass.trackIndex, ranges: pass.ranges, ripplingMarkers: ripplingMarkers, multicamGroups: multicamGroups) {
            case .ok(let report):
                next = edited
                sections += pass.ranges.count
                removedFrames += report.removedFrames
            case .refused(let reason):
                refusal = reason
            }
            if refusal != nil { break }
        }
        guard sections > 0 || refusal != nil else { return nil }
        return Result(timeline: next, sections: sections, removedFrames: removedFrames, refusal: refusal)
    }

    private static func timelineRange(clip: Clip, sourceStart: Double, sourceEnd: Double) -> FrameRange? {
        let s0 = max(sourceStart, Double(clip.trimStartFrame))
        let s1 = min(sourceEnd, Double(clip.trimStartFrame + clip.sourceFramesConsumed))
        guard s1 > s0, clip.speed > 0 else { return nil }
        let t0 = Double(clip.startFrame) + (s0 - Double(clip.trimStartFrame)) / clip.speed
        let t1 = Double(clip.startFrame) + (s1 - Double(clip.trimStartFrame)) / clip.speed
        let range = FrameRange(start: Int(t0.rounded()), end: Int(t1.rounded()))
        return range.length > 0 ? range : nil
    }
}
