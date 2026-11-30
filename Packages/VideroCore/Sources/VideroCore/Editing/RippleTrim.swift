import Foundation

/// A ripple trim: resized clips, the clips it shifts, and where a sync-locked track stopped it, if one did.
public struct RippleTrimPlan: Equatable, Sendable {
    public struct Resize: Equatable, Sendable {
        public let clipId: String
        public let trimStart: Int
        public let trimEnd: Int
        public let duration: Int
    }

    public let durationDelta: Int
    public let resizes: [Resize]
    public let shifts: [ClipShift]
    public let blockedAtFrame: Int?
    public var targetIds: Set<String> { Set(resizes.map(\.clipId)) }
}

extension Timeline {
    /// Multicam clips that share `clip`'s edge, so a ripple trim moves the whole group's cut.
    public func multicamRippleCohort(for clip: Clip, edge: TrimEdge) -> [Clip] {
        guard let groupId = clip.multicamGroupId else { return [clip] }
        let boundary = edge == .left ? clip.startFrame : clip.endFrame
        return multicamClips(of: groupId).compactMap { item in
            let sharesEdge = edge == .left ? item.clip.startFrame == boundary : item.clip.endFrame == boundary
            return sharesEdge ? item.clip : nil
        }
    }

    /// The clips a ripple trim of `clipId` resizes: its multicam cohort and, when `propagateToLinked`, linked partners.
    public func rippleTrimTargets(clipId: String, edge: TrimEdge, propagateToLinked: Bool) -> [Clip] {
        guard clip(id: clipId) != nil else { return [] }
        var targetIds: Set<String> = [clipId]
        var frontier = targetIds
        while !frontier.isEmpty {
            var added: Set<String> = []
            for id in frontier {
                guard let clip = clip(id: id) else { continue }
                for cohortClip in multicamRippleCohort(for: clip, edge: edge) where targetIds.insert(cohortClip.id).inserted {
                    added.insert(cohortClip.id)
                }
                if propagateToLinked {
                    for partnerId in linkedPartnerIds(of: id) where targetIds.insert(partnerId).inserted {
                        added.insert(partnerId)
                    }
                }
            }
            frontier = added
        }
        return tracks.flatMap(\.clips).filter { targetIds.contains($0.id) }
    }

    /// Why a ripple trim of `clipId` is refused, or nil when it may go ahead.
    public func rippleTrimRefusal(clipId: String, edge: TrimEdge, propagateToLinked: Bool, groups: [MulticamSource]) -> String? {
        guard let leadLoc = location(ofClip: clipId) else { return nil }
        let lead = tracks[leadLoc.trackIndex].clips[leadLoc.clipIndex]
        var shiftingTrackIds = Set(tracks.filter(\.syncLocked).map(\.id))
        shiftingTrackIds.insert(tracks[leadLoc.trackIndex].id)
        for target in rippleTrimTargets(clipId: clipId, edge: edge, propagateToLinked: propagateToLinked) {
            guard let loc = location(ofClip: target.id) else { continue }
            shiftingTrackIds.insert(tracks[loc.trackIndex].id)
        }
        let shiftPoint = edge == .left ? lead.startFrame : lead.endFrame
        return multicamManualRippleViolation(shiftingTrackIds: shiftingTrackIds, atFrame: shiftPoint, groups: groups)
    }

    /// Plans a non-destructive ripple trim, capped by the strictest linked or sync-locked constraint. Nil when refused or a no-op.
    public func planRippleTrim(
        clipId: String, edge: TrimEdge, deltaFrames: Int, propagateToLinked: Bool, groups: [MulticamSource]
    ) -> RippleTrimPlan? {
        guard deltaFrames != 0, let leadLoc = location(ofClip: clipId) else { return nil }
        let leadEnd = tracks[leadLoc.trackIndex].clips[leadLoc.clipIndex].endFrame
        let targetClips = rippleTrimTargets(clipId: clipId, edge: edge, propagateToLinked: propagateToLinked)
        let targetIds = Set(targetClips.map(\.id))
        guard rippleTrimRefusal(clipId: clipId, edge: edge, propagateToLinked: propagateToLinked, groups: groups) == nil else { return nil }

        // Each target's own source headroom caps how far it can ripple; bind to the smallest.
        let sourceDelta = targetClips
            .map { Self.rippleTrimDurationDelta(for: $0, edge: edge, delta: deltaFrames) }
            .min(by: { abs($0) < abs($1) }) ?? 0

        // Shrinking shifts sync-locked followers left; clamp to the tightest available room.
        var durationDelta = sourceDelta
        var blockedAtFrame: Int?
        if durationDelta < 0 {
            let targetShrinkRoom = targetClips.map { $0.durationFrames > 1 ? $0.durationFrames - 1 : 0 }.min() ?? 0
            durationDelta = Swift.max(durationDelta, -targetShrinkRoom)
            let limits = tracks.compactMap { track -> (room: Int, obstacle: Int)? in
                guard track.syncLocked, !track.clips.contains(where: { targetIds.contains($0.id) }) else { return nil }
                return Self.syncLockedLeftRoom(track: track, insertFrame: leadEnd)
            }
            if let tightest = limits.min(by: { $0.room < $1.room }), durationDelta < -tightest.room {
                durationDelta = -tightest.room
                blockedAtFrame = tightest.obstacle
            }
        }
        guard durationDelta != 0 || blockedAtFrame != nil else { return nil }

        // A right-edge duration change maps to the same source-frame edge drag; left flips sign.
        let resizes = targetClips.map { c -> RippleTrimPlan.Resize in
            let fields = c.trimValues(edge: edge, delta: edge == .right ? durationDelta : -durationDelta)
            return .init(clipId: c.id, trimStart: fields.trimStart, trimEnd: fields.trimEnd, duration: c.durationFrames + durationDelta)
        }

        var shifts: [ClipShift] = []
        for track in tracks {
            let targetEnd = track.clips.first { targetIds.contains($0.id) }?.endFrame
            guard targetEnd != nil || track.syncLocked else { continue }
            shifts += RippleEngine.computeRipplePush(
                clips: track.clips, insertFrame: targetEnd ?? leadEnd, pushAmount: durationDelta, excludeIds: targetIds
            )
        }
        return RippleTrimPlan(durationDelta: durationDelta, resizes: resizes, shifts: shifts, blockedAtFrame: blockedAtFrame)
    }

    /// Applies a ripple trim plan made for `leadClipId`; markers after the lead's end follow when `ripplingMarkers`.
    public mutating func applyRippleTrim(_ plan: RippleTrimPlan, leadClipId: String, ripplingMarkers: Bool) {
        let touched = plan.targetIds.union(plan.shifts.map(\.clipId))
        let leadEnd = clip(id: leadClipId)?.endFrame
        for r in plan.resizes {
            modifyClip(id: r.clipId) {
                $0.trimStartFrame = r.trimStart
                $0.trimEndFrame = r.trimEnd
                $0.setDuration(r.duration)
            }
        }
        applyShifts(plan.shifts)
        if ripplingMarkers, let leadEnd {
            markers = RippleEngine.rippleMarkers(markers, openingAt: leadEnd, by: plan.durationDelta)
        }
        for ti in tracks.indices where tracks[ti].clips.contains(where: { touched.contains($0.id) }) {
            tracks[ti].clips.sort { $0.startFrame < $1.startFrame }
        }
    }

    private static func syncLockedLeftRoom(track: Track, insertFrame: Int) -> (room: Int, obstacle: Int)? {
        guard let first = track.clips.filter({ $0.startFrame >= insertFrame }).map(\.startFrame).min() else { return nil }
        let prevEnd = track.clips.filter { $0.startFrame < insertFrame }.map(\.endFrame).max() ?? 0
        return (Swift.max(0, first - prevEnd), prevEnd)
    }

    private static func rippleTrimDurationDelta(for clip: Clip, edge: TrimEdge, delta: Int) -> Int {
        let fields = clip.trimValues(edge: edge, delta: delta)
        let sourceShift = (fields.trimStart - clip.trimStartFrame) + (fields.trimEnd - clip.trimEndFrame)
        return -Int((Double(sourceShift) / clip.speed).rounded())
    }
}
