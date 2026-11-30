import Foundation

/// One copied clip and where it sat relative to the copy's top-left clip.
public struct ClipClipboardEntry: Codable, Equatable, Sendable {
    public let clip: Clip
    public let trackOffset: Int
    public let frameOffset: Int
    public let sourceTrackId: String
    public let sourceTrackType: ClipType

    public init(clip: Clip, trackOffset: Int, frameOffset: Int, sourceTrackId: String, sourceTrackType: ClipType) {
        self.clip = clip
        self.trackOffset = trackOffset
        self.frameOffset = frameOffset
        self.sourceTrackId = sourceTrackId
        self.sourceTrackType = sourceTrackType
    }
}

/// A clip copy to place: its source and where it lands.
public struct ClipClonePlacement: Equatable, Sendable {
    public let source: Clip
    public let trackId: String
    public let startFrame: Int

    public init(source: Clip, trackId: String, startFrame: Int) {
        self.source = source
        self.trackId = trackId
        self.startFrame = startFrame
    }
}

extension Timeline {
    /// Clipboard entries for `ids`, ordered by track then start, offset from the topmost track and earliest start.
    public func clipboardEntries(for ids: Set<String>) -> [ClipClipboardEntry] {
        var captures: [(clip: Clip, trackIndex: Int)] = []
        for (ti, track) in tracks.enumerated() {
            for clip in track.clips where ids.contains(clip.id) { captures.append((clip, ti)) }
        }
        guard !captures.isEmpty else { return [] }
        captures.sort { a, b in
            if a.trackIndex != b.trackIndex { return a.trackIndex < b.trackIndex }
            if a.clip.startFrame != b.clip.startFrame { return a.clip.startFrame < b.clip.startFrame }
            return a.clip.id < b.clip.id
        }
        let minTrack = captures[0].trackIndex
        let minStart = captures.map(\.clip.startFrame).min() ?? 0
        return captures.map {
            ClipClipboardEntry(clip: $0.clip, trackOffset: $0.trackIndex - minTrack, frameOffset: $0.clip.startFrame - minStart,
                               sourceTrackId: tracks[$0.trackIndex].id, sourceTrackType: tracks[$0.trackIndex].type)
        }
    }

    /// Where a playhead paste lands: the anchor's own track when it still takes the clip, else the first track that does.
    public func pasteTrackIndex(for entries: [ClipClipboardEntry]) -> Int? {
        guard let anchor = entries.first else { return nil }
        if let index = tracks.firstIndex(where: { $0.id == anchor.sourceTrackId }), tracks[index].type.isCompatible(with: anchor.clip.mediaType) {
            return index
        }
        return tracks.firstIndex { $0.type.isCompatible(with: anchor.clip.mediaType) }
    }

    /// Placements for pasting `entries` with the anchor at `trackIndex` and `startFrame`. Entries that land off the
    /// track list, on an incompatible track, or would nest this timeline in itself are left out; `refused` names those nests.
    public func pastePlacements(
        _ entries: [ClipClipboardEntry], trackIndex: Int, startFrame: Int, resolve: (String) -> Timeline?
    ) -> (placements: [ClipClonePlacement], refusedNests: [Clip]) {
        guard tracks.indices.contains(trackIndex) else { return ([], []) }
        let baseFrame = Swift.max(0, startFrame)
        var placements: [ClipClonePlacement] = []
        var refused: [Clip] = []
        for entry in entries {
            let destination = trackIndex + entry.trackOffset
            guard tracks.indices.contains(destination), tracks[destination].type.isCompatible(with: entry.clip.mediaType) else { continue }
            if entry.clip.sourceClipType == .sequence, Self.nestingCreatesCycle(child: entry.clip.mediaRef, host: id, resolve: resolve) {
                refused.append(entry.clip)
                continue
            }
            placements.append(ClipClonePlacement(source: entry.clip, trackId: tracks[destination].id, startFrame: baseFrame + entry.frameOffset))
        }
        return (placements, refused)
    }

    /// Placements for an Option-drag duplicate: a copy of each moved clip at its destination, on compatible tracks only.
    public func duplicatePlacements(_ moves: [(clipId: String, toTrack: Int, toFrame: Int)]) -> [ClipClonePlacement] {
        moves.compactMap { move in
            guard let source = clip(id: move.clipId), tracks.indices.contains(move.toTrack),
                  tracks[move.toTrack].type.isCompatible(with: source.mediaType) else { return nil }
            return ClipClonePlacement(source: source, trackId: tracks[move.toTrack].id, startFrame: Swift.max(0, move.toFrame))
        }
    }

    /// Places fresh copies, overwriting what they land on. Copies keep a link group only when more than one member is copied,
    /// and never a multicam group. Returns the new ids.
    @discardableResult
    public mutating func cloneClips(_ placements: [ClipClonePlacement]) -> [String] {
        guard !placements.isEmpty else { return [] }
        var groupCounts: [String: Int] = [:]
        for p in placements {
            if let g = p.source.linkGroupId { groupCounts[g, default: 0] += 1 }
        }
        for p in placements {
            guard let ti = tracks.firstIndex(where: { $0.id == p.trackId }) else { continue }
            clearRegion(trackIndex: ti, start: p.startFrame, end: p.startFrame + p.source.durationFrames, pruning: false)
        }
        var groups: [String: String] = [:]
        var newIds: [String] = []
        for p in placements {
            guard let ti = tracks.firstIndex(where: { $0.id == p.trackId }) else { continue }
            var clone = p.source
            clone.startFrame = p.startFrame
            clone.freshenIds(groups: &groups)
            clone.multicamGroupId = nil
            if let oldGroup = p.source.linkGroupId, (groupCounts[oldGroup] ?? 0) <= 1 {
                clone.linkGroupId = nil
            }
            tracks[ti].clips.append(clone)
            newIds.append(clone.id)
        }
        for i in tracks.indices { tracks[i].clips.sort { $0.startFrame < $1.startFrame } }
        pruneEmptyTracks()
        return newIds
    }
}
