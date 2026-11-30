import Foundation

extension Array where Element == Timeline {
    /// The first `candidate(n)` from `start` up that no timeline is named.
    public func uniqueTimelineName(_ candidate: (Int) -> String, startingAt start: Int) -> String {
        let used = Set(map(\.name))
        var n = start
        while used.contains(candidate(n)) { n += 1 }
        return candidate(n)
    }

    public func nextTimelineName() -> String {
        uniqueTimelineName({ "Timeline \($0)" }, startingAt: count + 1)
    }

    public func duplicateTimelineName(for name: String) -> String {
        uniqueTimelineName({ $0 == 1 ? "\(name) copy" : "\(name) copy \($0)" }, startingAt: 1)
    }

    /// An empty timeline with `active`'s frame size and rate, named `name` or the next free "Timeline N".
    public func newTimeline(name: String?, matching active: Timeline) -> Timeline {
        var timeline = Timeline(name: name ?? nextTimelineName())
        timeline.fps = active.fps
        timeline.width = active.width
        timeline.height = active.height
        timeline.settingsConfigured = active.settingsConfigured
        return timeline
    }

    /// A copy of timeline `id` with fresh ids and a "copy" name, or nil if there is no such timeline.
    public func duplicate(of id: String) -> Timeline? {
        guard var copy = first(where: { $0.id == id }) else { return nil }
        copy.id = UUID().uuidString
        copy.name = duplicateTimelineName(for: copy.name)
        copy.regenerateIds()
        return copy
    }
}

extension Timeline {
    /// Fresh track, clip, group and marker ids for a duplicated timeline so ids stay unique project-wide.
    public mutating func regenerateIds() {
        var groups: [String: String] = [:]
        for ti in tracks.indices {
            tracks[ti].id = UUID().uuidString
            for ci in tracks[ti].clips.indices {
                tracks[ti].clips[ci].freshenIds(groups: &groups)
            }
        }
        for i in markers.indices { markers[i].id = UUID().uuidString }
    }

    /// Moves the clips `ids` into a new child timeline named `name` and puts linked nest carriers where they were.
    /// Returns the child and the carrier ids, or nil when no clip matches.
    public mutating func nestClips(ids: Set<String>, childName: String) -> (child: Timeline, carrierIds: Set<String>)? {
        var lanes: [(index: Int, type: ClipType, clips: [Clip])] = []
        for (i, track) in tracks.enumerated() {
            let picked = track.clips.filter { ids.contains($0.id) }
            if !picked.isEmpty { lanes.append((i, track.type, picked)) }
        }
        guard !lanes.isEmpty else { return nil }
        let all = lanes.flatMap(\.clips)
        let start = all.map(\.startFrame).min()!
        let duration = all.map(\.endFrame).max()! - start

        var child = Timeline(name: childName)
        child.fps = fps
        child.width = width
        child.height = height
        child.settingsConfigured = settingsConfigured
        child.tracks = lanes.map { lane in
            Track(type: lane.type, clips: lane.clips.map { clip in
                var c = clip
                c.startFrame -= start
                return c
            })
        }
        child.regenerateIds()

        for i in tracks.indices { tracks[i].clips.removeAll { ids.contains($0.id) } }
        let span = start..<(start + duration)
        func overlaps(_ index: Int) -> Bool {
            tracks[index].clips.contains { $0.startFrame < span.upperBound && $0.endFrame > span.lowerBound }
        }
        var videoIndex = lanes.first { $0.type != .audio }?.index
        var audioIndex = lanes.first { $0.type == .audio }?.index
        if let vi = videoIndex, overlaps(vi) {
            let inserted = insertTrack(Track(type: .video), at: vi)
            videoIndex = inserted
            if let ai = audioIndex, ai >= inserted { audioIndex = ai + 1 }
        }
        if let ai = audioIndex, overlaps(ai) {
            audioIndex = insertTrack(Track(type: .audio), at: ai + 1)
        }
        let carriers = insertNestCarriers(for: child, start: start, duration: duration, videoIndex: videoIndex, audioIndex: audioIndex)
        pruneEmptyTracks()
        return (child, carriers)
    }

    /// Inserts linked nest carrier clips for `child` on resolved tracks, clearing their span. Returns their ids.
    @discardableResult
    public mutating func insertNestCarriers(for child: Timeline, start: Int, duration: Int, videoIndex: Int?, audioIndex: Int?) -> Set<String> {
        let linkGroupId = videoIndex != nil && audioIndex != nil ? UUID().uuidString : nil
        var carrierIds: Set<String> = []
        if let vi = videoIndex {
            clearRegion(trackIndex: vi, start: start, end: start + duration, pruning: false)
            var clip = Clip(
                mediaRef: child.id, mediaType: .sequence, sourceClipType: .sequence, startFrame: start, durationFrames: duration,
                transform: Transform.fitting(sourceWidth: child.width, sourceHeight: child.height, canvasWidth: width, canvasHeight: height)
            )
            clip.linkGroupId = linkGroupId
            tracks[vi].clips.append(clip)
            tracks[vi].clips.sort { $0.startFrame < $1.startFrame }
            carrierIds.insert(clip.id)
        }
        if let ai = audioIndex {
            clearRegion(trackIndex: ai, start: start, end: start + duration, pruning: false)
            var clip = Clip(mediaRef: child.id, mediaType: .audio, sourceClipType: .sequence, startFrame: start, durationFrames: duration)
            clip.linkGroupId = linkGroupId
            tracks[ai].clips.append(clip)
            tracks[ai].clips.sort { $0.startFrame < $1.startFrame }
            carrierIds.insert(clip.id)
        }
        return carrierIds
    }

    /// Clips from `clipId` onward: on its track, or on every track.
    public func forwardSelection(from clipId: String, allTracks: Bool) -> Set<String> {
        guard let anchorLoc = location(ofClip: clipId) else { return [] }
        let anchorStart = tracks[anchorLoc.trackIndex].clips[anchorLoc.clipIndex].startFrame
        var ids: Set<String> = []
        for (trackIndex, track) in tracks.enumerated() where allTracks || trackIndex == anchorLoc.trackIndex {
            for clip in track.clips where clip.startFrame >= anchorStart { ids.insert(clip.id) }
        }
        return expandingToLinkGroups(ids)
    }

    /// The earliest selected clip (topmost on ties), which Select Forward starts from.
    public func forwardSelectionAnchor(in selected: Set<String>) -> String? {
        var best: (start: Int, trackIndex: Int, id: String)?
        for (ti, track) in tracks.enumerated() {
            for clip in track.clips where selected.contains(clip.id) {
                if best.map({ (clip.startFrame, ti) < ($0.start, $0.trackIndex) }) ?? true {
                    best = (clip.startFrame, ti, clip.id)
                }
            }
        }
        return best?.id
    }

    /// Trim edits that bring the start (`.left`) or end (`.right`) of each of `ids` under `frame` to it.
    public func trimToPlayheadEdits(clipIds ids: Set<String>, frame: Int, edge: TrimEdge) -> [(clipId: String, trimStartFrame: Int, trimEndFrame: Int)] {
        tracks.flatMap(\.clips).compactMap { clip in
            guard ids.contains(clip.id), frame > clip.startFrame, frame < clip.endFrame else { return nil }
            let delta = edge == .left ? frame - clip.startFrame : clip.endFrame - frame
            let sourceDelta = Int((Double(delta) * clip.speed).rounded())
            return edge == .left
                ? (clip.id, clip.trimStartFrame + sourceDelta, clip.trimEndFrame)
                : (clip.id, clip.trimStartFrame, clip.trimEndFrame + sourceDelta)
        }
    }
}
