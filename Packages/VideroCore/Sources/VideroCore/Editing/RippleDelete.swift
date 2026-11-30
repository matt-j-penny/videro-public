import Foundation

/// The outcome of a ripple delete of clips or a gap.
public enum RippleDeleteOutcome: Equatable, Sendable {
    case deleted
    case refused(String)
    case nothingToDelete
}

extension Timeline {
    /// Removes `ids` and closes their gaps on their tracks; sync-locked tracks without deletions shift by the same spans.
    public mutating func rippleDeleteClips(ids: Set<String>, ripplingMarkers: Bool, groups: [MulticamSource]) -> RippleDeleteOutcome {
        let removedRanges: [FrameRange] = tracks.flatMap(\.clips)
            .filter { ids.contains($0.id) }
            .map { FrameRange(start: $0.startFrame, end: $0.endFrame) }
        guard !removedRanges.isEmpty else { return .nothingToDelete }

        let shiftingIds = Set(tracks.filter { t in t.syncLocked || t.clips.contains { ids.contains($0.id) } }.map(\.id))
        for range in removedRanges {
            if let reason = multicamManualRippleViolation(shiftingTrackIds: shiftingIds, atFrame: range.end, groups: groups) {
                return .refused(reason)
            }
        }

        var shiftsByTrack: [Int: [ClipShift]] = [:]
        var markerRanges: [[FrameRange]] = []
        for ti in tracks.indices {
            let track = tracks[ti]
            if track.clips.contains(where: { ids.contains($0.id) }) {
                shiftsByTrack[ti] = RippleEngine.computeRippleShifts(clips: track.clips, removedIds: ids)
                markerRanges.append(track.clips.filter { ids.contains($0.id) }.map { FrameRange(start: $0.startFrame, end: $0.endFrame) })
            } else if track.syncLocked {
                let shifts = RippleEngine.computeRippleShiftsForRanges(clips: track.clips, removedRanges: removedRanges)
                if let reason = shiftRefusal(trackIndex: ti, shifts: shifts) { return .refused(reason) }
                shiftsByTrack[ti] = shifts
                markerRanges.append(removedRanges)
            }
        }

        removeClips(ids: ids)
        for shifts in shiftsByTrack.values { applyShifts(shifts) }
        if ripplingMarkers { markers = RippleEngine.rippleMarkers(markers, closing: markerRanges) }
        return .deleted
    }

    /// The empty span around `frame` on `trackIndex`, between the previous clip's end and the next clip's start.
    public func gap(trackIndex: Int, at frame: Int) -> GapSelection? {
        guard tracks.indices.contains(trackIndex) else { return nil }
        let clips = tracks[trackIndex].clips
        guard !clips.contains(where: { frame >= $0.startFrame && frame < $0.endFrame }),
              let nextStart = clips.map(\.startFrame).filter({ $0 > frame }).min() else { return nil }
        let prevEnd = clips.map(\.endFrame).filter { $0 <= frame }.max() ?? 0
        return GapSelection(trackIndex: trackIndex, range: FrameRange(start: prevEnd, end: nextStart))
    }

    /// Why closing `gap` is refused, or nil when it may close.
    public func rippleDeleteGapRefusal(_ gap: GapSelection, groups: [MulticamSource]) -> String? {
        let shiftingIds = Set(tracks.indices.filter { $0 == gap.trackIndex || tracks[$0].syncLocked }.map { tracks[$0].id })
        if let reason = multicamManualRippleViolation(shiftingTrackIds: shiftingIds, atFrame: gap.range.end, groups: groups) {
            return reason
        }
        for ti in tracks.indices where ti != gap.trackIndex && tracks[ti].syncLocked {
            let shifts = RippleEngine.computeRippleShiftsForRanges(clips: tracks[ti].clips, removedRanges: [gap.range])
            if let reason = shiftRefusal(trackIndex: ti, shifts: shifts) { return reason }
        }
        return nil
    }

    /// Closes an empty `gap` on its track and every sync-locked track.
    public mutating func rippleDeleteGap(_ gap: GapSelection, ripplingMarkers: Bool, groups: [MulticamSource]) -> RippleDeleteOutcome {
        guard tracks.indices.contains(gap.trackIndex), gap.range.length > 0,
              !tracks[gap.trackIndex].clips.contains(where: { $0.startFrame < gap.range.end && $0.endFrame > gap.range.start }) else {
            return .nothingToDelete
        }
        if let reason = rippleDeleteGapRefusal(gap, groups: groups) { return .refused(reason) }
        for ti in tracks.indices where ti == gap.trackIndex || tracks[ti].syncLocked {
            applyShifts(RippleEngine.computeRippleShiftsForRanges(clips: tracks[ti].clips, removedRanges: [gap.range]))
        }
        if ripplingMarkers { markers = RippleEngine.rippleMarkers(markers, closing: [[gap.range]]) }
        return .deleted
    }
}
