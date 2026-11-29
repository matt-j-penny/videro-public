import Foundation

public struct RippleRangesReport: Sendable {
    public let removedFrames: Int
    public let clearedTracks: Int
    public let shiftedClips: Int
    public let anchorTrackIndex: Int
    public let resultingFragments: [(clipId: String, startFrame: Int, durationFrames: Int)]
    public let removedClipIds: [String]
}

public enum RippleRangesOutcome: Sendable {
    case ok(RippleRangesReport)
    case refused(String)
}

extension Timeline {
    @discardableResult
    public mutating func applyShifts(_ shifts: [ClipShift]) -> Int {
        var applied = 0
        for shift in shifts {
            guard let loc = location(ofClip: shift.clipId) else { continue }
            tracks[loc.trackIndex].clips[loc.clipIndex].startFrame = shift.newStartFrame
            applied += 1
        }
        return applied
    }

    /// Why shifting `trackIndex` by `shifts` can't happen (a collision or a negative start), or nil when it can.
    public func shiftRefusal(trackIndex: Int, shifts: [ClipShift]) -> String? {
        guard !shifts.isEmpty, tracks.indices.contains(trackIndex) else { return nil }
        let track = tracks[trackIndex]
        let label = trackDesignation(at: trackIndex)
        let shiftMap = Dictionary(uniqueKeysWithValues: shifts.map { ($0.clipId, $0.newStartFrame) })
        var intervals: [FrameRange] = []
        for clip in track.clips {
            let start = shiftMap[clip.id] ?? clip.startFrame
            if start < 0 {
                return "Sync-locked track \"\(label)\" would move past the timeline start."
            }
            intervals.append(FrameRange(start: start, end: start + clip.durationFrames))
        }
        intervals.sort { $0.start < $1.start }
        for i in 1..<intervals.count where intervals[i].start < intervals[i-1].end {
            return "Sync-locked track \"\(label)\" doesn't have room to ripple."
        }
        return nil
    }

    /// Why shifting only `shiftingTrackIds` would split a multicam group across moving and fixed tracks.
    public func multicamAtomicityViolation(shiftingTrackIds: Set<String>, groups: [MulticamSource]) -> String? {
        var groupTracks: [String: Set<String>] = [:]
        for track in tracks {
            for gid in Set(track.clips.compactMap(\.multicamGroupId)) {
                groupTracks[gid, default: []].insert(track.id)
            }
        }
        for (gid, trackIds) in groupTracks {
            let moving = trackIds.intersection(shiftingTrackIds)
            guard !moving.isEmpty, moving != trackIds else { continue }
            let name = groups.first { $0.id == gid }?.name ?? "Multicam"
            let stranded = tracks.indices
                .filter { !shiftingTrackIds.contains(tracks[$0].id) && trackIds.contains(tracks[$0].id) }
                .map { trackDesignation(at: $0) }
            return "Can't shift part of multicam group \"\(name)\" — \(stranded.joined(separator: ", ")) would stay behind and desync."
        }
        return nil
    }

    /// Removes `ranges` from `trackIndex`, its linked partners and sync-locked tracks, and closes the gaps.
    public mutating func rippleDeleteRanges(
        onTrack trackIndex: Int,
        ranges: [FrameRange],
        ignoringSyncLockOf ignoreSyncLockTrackIndices: Set<Int> = [],
        ripplingMarkers: Bool,
        multicamGroups: [MulticamSource]
    ) -> RippleRangesOutcome {
        guard tracks.indices.contains(trackIndex) else {
            return .refused("Track index out of range: \(trackIndex)")
        }
        let ignoredTrackIds = Set(ignoreSyncLockTrackIndices.compactMap {
            tracks.indices.contains($0) ? tracks[$0].id : nil
        })
        let merged = RippleEngine.mergeRanges(ranges.filter { $0.length > 0 })
        guard !merged.isEmpty else { return .refused("No non-empty ranges to delete") }
        let totalRemoved = merged.reduce(0) { $0 + $1.length }

        let anchorTrackId = tracks[trackIndex].id
        var clearTrackIds: Set<String> = [anchorTrackId]
        for track in tracks where track.syncLocked && !ignoredTrackIds.contains(track.id) {
            clearTrackIds.insert(track.id)
        }
        // Ensure all linked partners of affected clips are included to keep A/V in sync.
        var frontier = clearTrackIds
        while !frontier.isEmpty {
            var added: Set<String> = []
            for tid in frontier {
                guard let ti = tracks.firstIndex(where: { $0.id == tid }) else { continue }
                for clip in tracks[ti].clips
                where clip.linkGroupId != nil && merged.contains(where: { $0.start < clip.endFrame && $0.end > clip.startFrame }) {
                    for pid in linkedPartnerIds(of: clip.id) {
                        guard let l = location(ofClip: pid) else { continue }
                        let partnerTid = tracks[l.trackIndex].id
                        if clearTrackIds.insert(partnerTid).inserted { added.insert(partnerTid) }
                    }
                }
            }
            frontier = added
        }

        let shiftingIds = clearTrackIds.union(
            tracks.filter { $0.syncLocked && !ignoredTrackIds.contains($0.id) }.map(\.id)
        )
        if let reason = multicamAtomicityViolation(shiftingTrackIds: shiftingIds, groups: multicamGroups) {
            return .refused(reason)
        }

        // Refuse up front if a sync-locked follower can't absorb the shift after clearing.
        for ti in tracks.indices {
            let track = tracks[ti]
            guard !clearTrackIds.contains(track.id), track.syncLocked, !ignoredTrackIds.contains(track.id) else { continue }
            let shifts = RippleEngine.computeRippleShiftsForRanges(clips: track.clips, removedRanges: merged)
            if let reason = shiftRefusal(trackIndex: ti, shifts: shifts) {
                return .refused(reason)
            }
        }

        let anchorBeforeIds = Set(tracks[trackIndex].clips.map(\.id))

        var shiftedClips = 0
        for tid in clearTrackIds {
            guard let ti = tracks.firstIndex(where: { $0.id == tid }) else { continue }
            for r in merged {
                clearRegion(trackIndex: ti, start: r.start, end: r.end, pruning: false)
            }
        }
        for ti in tracks.indices {
            let track = tracks[ti]
            guard clearTrackIds.contains(track.id) || (track.syncLocked && !ignoredTrackIds.contains(track.id)) else { continue }
            let shifts = RippleEngine.computeRippleShiftsForRanges(clips: track.clips, removedRanges: merged)
            shiftedClips += applyShifts(shifts)
            tracks[ti].clips.sort { $0.startFrame < $1.startFrame }
        }
        if ripplingMarkers {
            markers = RippleEngine.rippleMarkers(markers, closing: [merged])
        }

        // Anchor track's post-cut layout (surviving + new fragments) so the caller needn't re-read.
        let anchorTi = tracks.firstIndex { $0.id == anchorTrackId } ?? trackIndex
        let afterClips = tracks[anchorTi].clips
        let afterIds = Set(afterClips.map(\.id))
        let fragments = afterClips
            .filter { afterIds.subtracting(anchorBeforeIds).contains($0.id) || anchorBeforeIds.contains($0.id) }
            .sorted { $0.startFrame < $1.startFrame }
            .map { (clipId: $0.id, startFrame: $0.startFrame, durationFrames: $0.durationFrames) }
        return .ok(RippleRangesReport(
            removedFrames: totalRemoved,
            clearedTracks: clearTrackIds.count,
            shiftedClips: shiftedClips,
            anchorTrackIndex: anchorTi,
            resultingFragments: fragments,
            removedClipIds: Array(anchorBeforeIds.subtracting(afterIds))
        ))
    }
}
