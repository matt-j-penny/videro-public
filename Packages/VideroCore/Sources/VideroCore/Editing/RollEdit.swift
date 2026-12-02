import Foundation

extension Timeline {
    /// The clip that starts exactly where `clipId` ends on its track, which a roll at that cut trims with it.
    public func rollPartner(ofClip clipId: String) -> String? {
        guard let loc = location(ofClip: clipId) else { return nil }
        let end = tracks[loc.trackIndex].clips[loc.clipIndex].endFrame
        return tracks[loc.trackIndex].clips.first { $0.startFrame == end && $0.id != clipId }?.id
    }

    /// Trim edits that move the cut between `leftClipId` and the clip butted after it by `deltaFrames`: the left clip's
    /// end and the right clip's start move together, so nothing else on the timeline moves. The delta is capped by both
    /// clips' source and length (and their linked partners' when `propagateToLinked`). Empty when refused or a no-op.
    public func rollEdits(
        leftClipId: String, rightClipId: String, deltaFrames: Int, propagateToLinked: Bool,
        nestedTimeline: (String) -> Timeline?
    ) -> (deltaFrames: Int, edits: [(clipId: String, trimStartFrame: Int, trimEndFrame: Int)]) {
        guard let left = clip(id: leftClipId), let right = clip(id: rightClipId), right.startFrame == left.endFrame,
              let leftLoc = location(ofClip: leftClipId), let rightLoc = location(ofClip: rightClipId),
              leftLoc.trackIndex == rightLoc.trackIndex,
              left.multicamGroupId == nil, right.multicamGroupId == nil else { return (0, []) }
        func applied(_ edits: [(clipId: String, trimStartFrame: Int, trimEndFrame: Int)], lead: Clip, edge: TrimEdge) -> Int {
            guard let edit = edits.first(where: { $0.clipId == lead.id }) else { return 0 }
            let speed = max(lead.speed, 0.001)
            return edge == .right
                ? Int((Double(lead.trimEndFrame - edit.trimEndFrame) / speed).rounded())
                : Int((Double(edit.trimStartFrame - lead.trimStartFrame) / speed).rounded())
        }
        var delta = deltaFrames
        let leftCap = applied(trimEdits(clipId: leftClipId, edge: .right, deltaFrames: delta,
                                        propagateToLinked: propagateToLinked, nestedTimeline: nestedTimeline), lead: left, edge: .right)
        delta = abs(leftCap) < abs(delta) ? leftCap : delta
        let rightCap = applied(trimEdits(clipId: rightClipId, edge: .left, deltaFrames: delta,
                                         propagateToLinked: propagateToLinked, nestedTimeline: nestedTimeline), lead: right, edge: .left)
        delta = abs(rightCap) < abs(delta) ? rightCap : delta
        guard delta != 0 else { return (0, []) }
        let edits = trimEdits(clipId: leftClipId, edge: .right, deltaFrames: delta, propagateToLinked: propagateToLinked, nestedTimeline: nestedTimeline)
            + trimEdits(clipId: rightClipId, edge: .left, deltaFrames: delta, propagateToLinked: propagateToLinked, nestedTimeline: nestedTimeline)
        return (delta, edits)
    }

    /// Applies a roll from `rollEdits`; the rolled clips never clear each other.
    public mutating func applyRoll(_ edits: [(clipId: String, trimStartFrame: Int, trimEndFrame: Int)]) {
        let batch = Set(edits.map(\.clipId))
        for edit in edits {
            trimClip(id: edit.clipId, trimStartFrame: edit.trimStartFrame, trimEndFrame: edit.trimEndFrame, protecting: batch)
        }
    }
}
