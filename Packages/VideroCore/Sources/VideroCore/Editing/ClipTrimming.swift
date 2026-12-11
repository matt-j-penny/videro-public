import Foundation

public enum TrimEdge: String, Sendable {
    case left, right
}

extension Clip {
    /// Image and text clips have no source-length bound, so their trim fields may go negative.
    public var hasUnboundedSource: Bool { mediaType == .image || mediaType.isGenerated }

    /// New trim fields after moving `edge` by `delta` timeline frames.
    public func trimValues(edge: TrimEdge, delta: Int) -> (trimStart: Int, trimEnd: Int) {
        let sourceDelta = Int((Double(delta) * speed).rounded())
        switch edge {
        case .left:
            let newStart = trimStartFrame + sourceDelta
            return (hasUnboundedSource ? newStart : max(0, newStart), trimEndFrame)
        case .right:
            let newEnd = trimEndFrame - sourceDelta
            return (trimStartFrame, hasUnboundedSource ? newEnd : max(0, newEnd))
        }
    }

    /// Unused source after the clip. A nested timeline's comes from the child's live length; `nestedTimeline` runs only for those.
    public func effectiveTrimEnd(nestedTimeline: (String) -> Timeline?) -> Int {
        guard sourceClipType == .sequence, let child = nestedTimeline(mediaRef) else { return trimEndFrame }
        return max(0, child.totalFrames - trimStartFrame - durationFrames)
    }

    /// Source frames both trims and the played span cover together.
    public func sourceLengthFrames(nestedTimeline: (String) -> Timeline?) -> Int {
        trimStartFrame + sourceFramesConsumed + effectiveTrimEnd(nestedTimeline: nestedTimeline)
    }
}

extension Timeline {
    /// Trim edits for dragging `edge` of `clipId` by `deltaFrames`, with linked partners when `propagateToLinked`.
    /// All targets share one delta, capped by the tightest clip, so linked clips keep the same edges.
    /// `extraBounds` adds limits such as multicam neighbours; nil means none.
    public func trimEdits(
        clipId: String,
        edge: TrimEdge,
        deltaFrames: Int,
        propagateToLinked: Bool,
        nestedTimeline: (String) -> Timeline?,
        extraBounds: (Clip) -> (left: Int, right: Int)? = { _ in nil }
    ) -> [(clipId: String, trimStartFrame: Int, trimEndFrame: Int)] {
        guard let loc = location(ofClip: clipId) else { return [] }
        var targets = [tracks[loc.trackIndex].clips[loc.clipIndex]]
        if propagateToLinked {
            targets += linkedPartnerIds(of: clipId).compactMap { id in
                location(ofClip: id).map { tracks[$0.trackIndex].clips[$0.clipIndex] }
            }
        }
        var delta = deltaFrames
        for target in targets {
            guard let bounds = extraBounds(target) else { continue }
            delta = edge == .left ? max(delta, -bounds.left) : min(delta, bounds.right)
        }
        for target in targets {
            let room = target.durationFrames - 1
            delta = edge == .left ? min(delta, room) : max(delta, -room)
            guard !target.hasUnboundedSource else { continue }
            let speed = max(target.speed, 0.001)
            switch edge {
            case .left:
                delta = max(delta, -Int((Double(target.trimStartFrame) / speed).rounded(.down)))
            case .right:
                let trimEnd = target.effectiveTrimEnd(nestedTimeline: nestedTimeline)
                delta = min(delta, Int((Double(trimEnd) / speed).rounded(.down)))
            }
        }
        guard delta != 0 else { return [] }
        return targets.map { clip in
            let values = clip.trimValues(edge: edge, delta: delta)
            return (clip.id, values.trimStart, values.trimEnd)
        }
    }

    /// Sets a clip's trim, moving its start and length to match, and clears what it grows over on its track.
    /// `protecting` clips are never cleared.
    public mutating func trimClip(id: String, trimStartFrame: Int, trimEndFrame: Int, protecting: Set<String> = []) {
        guard let loc = location(ofClip: id) else { return }
        let clip = tracks[loc.trackIndex].clips[loc.clipIndex]
        let deltaStartTimeline = Int((Double(trimStartFrame - clip.trimStartFrame) / clip.speed).rounded())
        let deltaEndTimeline = Int((Double(trimEndFrame - clip.trimEndFrame) / clip.speed).rounded())
        let newDuration = clip.durationFrames - deltaStartTimeline - deltaEndTimeline
        let newStartFrame = clip.startFrame + deltaStartTimeline
        let newEndFrame = newStartFrame + newDuration
        let protected = protecting.union([id])
        if newStartFrame < clip.startFrame {
            clearRegion(trackIndex: loc.trackIndex, start: newStartFrame, end: clip.startFrame, pruning: false, excluding: protected)
        }
        if newEndFrame > clip.endFrame {
            clearRegion(trackIndex: loc.trackIndex, start: clip.endFrame, end: newEndFrame, pruning: false, excluding: protected)
        }
        guard let now = location(ofClip: id) else { return }
        tracks[now.trackIndex].clips[now.clipIndex].trimStartFrame = trimStartFrame
        tracks[now.trackIndex].clips[now.clipIndex].trimEndFrame = trimEndFrame
        tracks[now.trackIndex].clips[now.clipIndex].startFrame = newStartFrame
        tracks[now.trackIndex].clips[now.clipIndex].setDuration(newDuration)
        tracks[now.trackIndex].clips.sort { $0.startFrame < $1.startFrame }
    }

    /// Overwrite: trims, splits or removes clips on a track so `[start, end)` is empty. Splits take linked partners along.
    public mutating func clearRegion(trackIndex: Int, start: Int, end: Int, pruning: Bool = true, excluding: Set<String> = []) {
        guard tracks.indices.contains(trackIndex) else { return }
        let actions = OverwriteEngine.computeOverwrite(
            clips: tracks[trackIndex].clips.filter { !excluding.contains($0.id) },
            regionStart: start,
            regionEnd: end
        )
        for action in actions {
            switch action {
            case .remove(let clipId):
                removeClips(ids: [clipId], pruningEmptyTracks: pruning)
            case .trimEnd(let clipId, let newDuration):
                guard let loc = location(ofClip: clipId) else { continue }
                let clip = tracks[loc.trackIndex].clips[loc.clipIndex]
                let sourceDelta = Int((Double(clip.durationFrames - newDuration) * clip.speed).rounded())
                tracks[loc.trackIndex].clips[loc.clipIndex].trimEndFrame = clip.trimEndFrame + sourceDelta
                tracks[loc.trackIndex].clips[loc.clipIndex].setDuration(newDuration)
            case .trimStart(let clipId, let newStartFrame, let newTrimStart, let newDuration):
                guard let loc = location(ofClip: clipId) else { continue }
                tracks[loc.trackIndex].clips[loc.clipIndex].startFrame = newStartFrame
                tracks[loc.trackIndex].clips[loc.clipIndex].trimStartFrame = newTrimStart
                tracks[loc.trackIndex].clips[loc.clipIndex].setDuration(newDuration)
            case .split(let clipId, _, _, _, _, _):
                guard let loc = location(ofClip: clipId) else { continue }
                splitClipGroup(id: clipId, atFrame: start)
                guard tracks.indices.contains(loc.trackIndex),
                      let right = tracks[loc.trackIndex].clips.first(where: { $0.startFrame == start && $0.id != clipId })
                else { continue }
                if right.endFrame > end { splitClipGroup(id: right.id, atFrame: end) }
                removeClips(ids: [right.id], pruningEmptyTracks: pruning)
            }
        }
    }
}
