import Foundation

extension Timeline {
    /// Clips that keep their row when `leadClipId` changes track: its linked partners, and clips that can't go on the lead's track type.
    public func pinnedCompanionIds(leadClipId: String, leadTrackType: ClipType) -> Set<String> {
        let clips = tracks.flatMap(\.clips)
        let leadLink = clips.first(where: { $0.id == leadClipId })?.linkGroupId
        var pinned: Set<String> = []
        for clip in clips where clip.id != leadClipId {
            if let leadLink, clip.linkGroupId == leadLink {
                pinned.insert(clip.id)
            } else if !leadTrackType.isCompatible(with: clip.mediaType) {
                pinned.insert(clip.id)
            }
        }
        return pinned
    }

    /// The largest track shift up to `proposed` that lands every mover on an existing, type-compatible track.
    public func clampedTrackDelta(movers: [(clipId: String, originalTrack: Int)], proposed: Int) -> Int {
        let clipsById = Dictionary(tracks.flatMap(\.clips).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let step = proposed >= 0 ? -1 : 1
        var delta = proposed
        while delta != 0 {
            let fits = movers.allSatisfy { mover in
                let destination = mover.originalTrack + delta
                guard tracks.indices.contains(destination), let clip = clipsById[mover.clipId] else { return false }
                return tracks[destination].type.isCompatible(with: clip.mediaType)
            }
            if fits { return delta }
            delta += step
        }
        return 0
    }

    /// Rigid drag: every participant shifts by one frame delta (never before frame 0); unpinned ones also shift rows.
    public static func translationMoves(
        participants: [(clipId: String, trackIndex: Int, frame: Int)],
        frameDelta: Int,
        trackDelta: Int,
        pinned: Set<String>
    ) -> [(clipId: String, toTrack: Int, toFrame: Int)] {
        guard let minimumFrame = participants.map(\.frame).min() else { return [] }
        let delta = max(-minimumFrame, frameDelta)
        return participants.map { item in
            (item.clipId, pinned.contains(item.clipId) ? item.trackIndex : item.trackIndex + trackDelta, item.frame + delta)
        }
    }

    /// Drag onto a track just inserted at `newTrackIndex`: unpinned clips from the lead's row hop to it, rows at or below
    /// it shift down one, and everything moves by one frame delta (never before frame 0).
    public static func newTrackMoves(
        participants: [(clipId: String, trackIndex: Int, frame: Int)],
        frameDelta: Int,
        leadTrack: Int,
        newTrackIndex: Int,
        pinned: Set<String>
    ) -> [(clipId: String, toTrack: Int, toFrame: Int)] {
        guard let minimumFrame = participants.map(\.frame).min() else { return [] }
        let delta = max(-minimumFrame, frameDelta)
        return participants.map { item in
            let hops = !pinned.contains(item.clipId) && item.trackIndex == leadTrack
            let shifted = item.trackIndex >= newTrackIndex ? item.trackIndex + 1 : item.trackIndex
            return (item.clipId, hops ? newTrackIndex : shifted, item.frame + delta)
        }
    }

    /// Moves that can apply: the clip exists, the destination track exists and takes the clip's track type; frames floor at 0.
    public func resolvedMoves(_ moves: [(clipId: String, toTrack: Int, toFrame: Int)]) -> [(clipId: String, toTrack: Int, toFrame: Int)] {
        moves.compactMap { move in
            guard let loc = location(ofClip: move.clipId), tracks.indices.contains(move.toTrack),
                  tracks[move.toTrack].type.isCompatible(with: tracks[loc.trackIndex].type) else { return nil }
            return (move.clipId, move.toTrack, max(0, move.toFrame))
        }
    }

    /// Applies resolved moves together: lifts the clips, overwrites each destination range, then places them.
    public mutating func applyMoves(_ moves: [(clipId: String, toTrack: Int, toFrame: Int)]) {
        let infos: [(clip: Clip, toTrackId: String, toFrame: Int)] = moves.compactMap { move in
            guard let loc = location(ofClip: move.clipId), tracks.indices.contains(move.toTrack) else { return nil }
            return (tracks[loc.trackIndex].clips[loc.clipIndex], tracks[move.toTrack].id, move.toFrame)
        }
        guard !infos.isEmpty else { return }
        let movedIds = Set(infos.map(\.clip.id))
        for index in tracks.indices {
            tracks[index].clips.removeAll { movedIds.contains($0.id) }
        }
        // Pinned by track id: clearing can prune and shift indices.
        for info in infos {
            guard let index = tracks.firstIndex(where: { $0.id == info.toTrackId }) else { continue }
            clearRegion(trackIndex: index, start: info.toFrame, end: info.toFrame + info.clip.durationFrames, pruning: false)
        }
        for info in infos {
            guard let index = tracks.firstIndex(where: { $0.id == info.toTrackId }) else { continue }
            var clip = info.clip
            clip.startFrame = info.toFrame
            tracks[index].clips.append(clip)
        }
        for index in tracks.indices { tracks[index].clips.sort { $0.startFrame < $1.startFrame } }
        pruneEmptyTracks()
    }
}
