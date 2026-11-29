import Foundation

extension Timeline {
    /// `ids` plus every clip sharing a link group with one of them.
    public func expandingToLinkGroups(_ ids: Set<String>) -> Set<String> {
        let groups = Set(tracks.flatMap { $0.clips.filter { ids.contains($0.id) }.compactMap(\.linkGroupId) })
        guard !groups.isEmpty else { return ids }
        return ids.union(tracks.flatMap { $0.clips.filter { $0.linkGroupId.map(groups.contains) == true }.map(\.id) })
    }

    /// For a single-clip frame move, the linked-partner moves that keep audio and video in sync.
    public func partnerMoves(forMoveOf clipId: String, toFrame: Int) -> [(clipId: String, toFrame: Int)] {
        guard let lead = location(ofClip: clipId) else { return [] }
        let delta = toFrame - tracks[lead.trackIndex].clips[lead.clipIndex].startFrame
        guard delta != 0 else { return [] }
        return linkedPartnerIds(of: clipId).compactMap { pid in
            guard let pLoc = location(ofClip: pid) else { return nil }
            return (clipId: pid, toFrame: max(0, tracks[pLoc.trackIndex].clips[pLoc.clipIndex].startFrame + delta))
        }
    }

    public func multicamClips(of groupId: String) -> [(trackIndex: Int, clip: Clip)] {
        tracks.indices.flatMap { ti in
            tracks[ti].clips.filter { $0.multicamGroupId == groupId }.map { (ti, $0) }
        }
    }

    /// Why `moves` would break a multicam group (part of it moving, or a camera changing lanes), or nil.
    public func multicamMoveViolation(moves: [(clipId: String, toTrack: Int, toFrame: Int)], groups: [MulticamSource]) -> String? {
        let infos = moves.compactMap { m in location(ofClip: m.clipId).map { (tracks[$0.trackIndex].clips[$0.clipIndex], $0.trackIndex, m.toTrack, m.toFrame) } }
        let movedIds = Set(infos.map { $0.0.id })
        let horizontal = infos.contains { $0.0.startFrame != $0.3 }
        let laneChange = infos.contains { $0.0.multicamGroupId != nil && $0.0.mediaType != .audio && $0.1 != $0.2 }
        guard horizontal || laneChange else { return nil }
        if laneChange { return "Can't move a multicam camera clip to another track — the group's program track stays fixed." }
        for gid in Set(infos.compactMap { $0.0.multicamGroupId }) {
            let leftBehind = Set(multicamClips(of: gid).map { $0.clip.id }).subtracting(movedIds)
            if !leftBehind.isEmpty {
                let name = groups.first { $0.id == gid }?.name ?? "Multicam"
                return "Can't move part of multicam group \"\(name)\" — its clips stay in sync and move together."
            }
        }
        return nil
    }
}

extension Clip {
    /// The span of source frames the clip shows, after trim and speed.
    public var visibleSourceFrames: (start: Double, end: Double) {
        let start = Double(trimStartFrame)
        return (start, start + Double(durationFrames) * max(speed, 0.0001))
    }
}

extension Timeline {
    public func clip(id: String) -> Clip? {
        location(ofClip: id).map { tracks[$0.trackIndex].clips[$0.clipIndex] }
    }

    /// Applies `modify` to the clip with `id`, if there is one.
    public mutating func modifyClip(id: String, _ modify: (inout Clip) -> Void) {
        guard let loc = location(ofClip: id) else { return }
        modify(&tracks[loc.trackIndex].clips[loc.clipIndex])
    }

    /// Linked partners that take a timing change (duration, trim, speed) made to `clipIds`.
    public func timingPropagationPartners(of clipIds: Set<String>) -> Set<String> {
        Set(clipIds.flatMap { linkedPartnerIds(of: $0) }).subtracting(clipIds)
    }
}
