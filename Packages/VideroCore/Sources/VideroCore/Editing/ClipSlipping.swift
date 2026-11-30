import Foundation

extension Clip {
    /// Slipping needs bounded source material and a clip outside a multicam group.
    public var isSlipEligible: Bool {
        mediaType != .image && mediaType != .text && multicamGroupId == nil
    }
}

extension Timeline {
    /// Linked partners of `clipId` that slip with it.
    public func slipPartnerIds(of clipId: String) -> [String] {
        linkedPartnerIds(of: clipId).filter { clip(id: $0)?.isSlipEligible ?? false }
    }

    private func slipTargets(clipId: String, propagateToLinked: Bool) -> [Clip] {
        guard let lead = clip(id: clipId) else { return [] }
        let partners = propagateToLinked ? slipPartnerIds(of: clipId).compactMap(clip(id:)) : []
        return ([lead] + partners).filter(\.isSlipEligible)
    }

    /// How far, in timeline frames, the slip can go right (revealing earlier source) and left, over every target.
    public func slipHeadroom(
        clipId: String, propagateToLinked: Bool, nestedTimeline: (String) -> Timeline?
    ) -> (right: Int, left: Int) {
        var right = Int.max, left = Int.max
        for c in slipTargets(clipId: clipId, propagateToLinked: propagateToLinked) {
            let speed = max(c.speed, 0.001)
            right = Swift.min(right, Int((Double(c.trimStartFrame) / speed).rounded(.down)))
            left = Swift.min(left, Int((Double(c.effectiveTrimEnd(nestedTimeline: nestedTimeline)) / speed).rounded(.down)))
        }
        return (right == .max ? 0 : right, left == .max ? 0 : left)
    }

    /// Source-frame shifts for slipping `clipId` by `deltaFrames` timeline frames: positive reveals earlier material.
    /// The delta is capped by the tightest target; each clip's shift goes through its own speed. Empty when nothing moves.
    public func slipEdits(
        clipId: String, deltaFrames: Int, propagateToLinked: Bool, nestedTimeline: (String) -> Timeline?
    ) -> [(clipId: String, trimStartFrame: Int, trimEndFrame: Int)] {
        let targets = slipTargets(clipId: clipId, propagateToLinked: propagateToLinked)
        let headroom = slipHeadroom(clipId: clipId, propagateToLinked: propagateToLinked, nestedTimeline: nestedTimeline)
        guard !targets.isEmpty else { return [] }
        let delta = Swift.max(-headroom.left, Swift.min(headroom.right, deltaFrames))
        guard delta != 0 else { return [] }
        let edits = targets.map { c -> (clipId: String, trimStartFrame: Int, trimEndFrame: Int) in
            let sourceDelta = Int((Double(delta) * c.speed).rounded())
            let applied = Swift.max(-c.effectiveTrimEnd(nestedTimeline: nestedTimeline), Swift.min(c.trimStartFrame, sourceDelta))
            return (c.id, c.trimStartFrame - applied, c.trimEndFrame + applied)
        }
        guard zip(edits, targets).contains(where: { $0.trimStartFrame != $1.trimStartFrame }) else { return [] }
        return edits
    }

    /// Slips `clipId` (and its linked partners when `propagateToLinked`). Returns the slipped ids.
    @discardableResult
    public mutating func slipClip(
        id clipId: String, deltaFrames: Int, propagateToLinked: Bool, nestedTimeline: (String) -> Timeline?
    ) -> [String] {
        let edits = slipEdits(clipId: clipId, deltaFrames: deltaFrames, propagateToLinked: propagateToLinked, nestedTimeline: nestedTimeline)
        for edit in edits {
            modifyClip(id: edit.clipId) {
                $0.trimStartFrame = edit.trimStartFrame
                $0.trimEndFrame = edit.trimEndFrame
            }
        }
        return edits.map(\.clipId)
    }
}
