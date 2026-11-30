import Foundation

extension Timeline {
    /// A clip's length after changing its speed from `speed` to `newSpeed`, keeping the same source span.
    public static func retimedDurationFrames(durationFrames: Int, speed: Double, newSpeed: Double) -> Int {
        Swift.max(1, Int((Double(durationFrames) * speed / newSpeed).rounded()))
    }

    /// `ids` plus the retimable linked partners that must change speed with them to stay in sync.
    public func speedEditTargetIds(for ids: [String]) -> [String] {
        let partners = timingPropagationPartners(of: Set(ids)).filter { clip(id: $0)?.supportsRetiming == true }.sorted()
        return ids + partners
    }

    /// Why a speed change on `ids` is refused, or nil.
    public func retimeRefusal(clipIds: [String]) -> String? {
        clipIds.contains { clip(id: $0)?.multicamGroupId != nil }
            ? "Can't change speed on a multicam clip — it would slip out of sync with the group."
            : nil
    }

    /// Sets a clip's speed from `basis` (the clip before an interactive change began), retiming its keyframes, word timings
    /// and fades. With `ripple`, the clips butted against its old end move with the new end.
    public mutating func retimeClip(id: String, newSpeed: Double, basis: Clip? = nil, ripple: Bool = true) {
        guard let loc = location(ofClip: id) else { return }
        let ti = loc.trackIndex
        let clip = tracks[ti].clips[loc.clipIndex]
        guard clip.supportsRetiming else { return }
        let basis = basis ?? clip
        let newDuration = Self.retimedDurationFrames(durationFrames: basis.durationFrames, speed: basis.speed, newSpeed: newSpeed)
        let oldDuration = clip.durationFrames
        let oldEnd = clip.endFrame

        tracks[ti].clips[loc.clipIndex].speed = newSpeed
        tracks[ti].clips[loc.clipIndex].durationFrames = newDuration
        // Keyframe offsets are clip-relative, so retime them before the clamp drops them.
        tracks[ti].clips[loc.clipIndex].rescaleWordTimings(from: oldDuration)
        tracks[ti].clips[loc.clipIndex].rescaleKeyframes(by: Double(newDuration) / Double(oldDuration))
        tracks[ti].clips[loc.clipIndex].clampKeyframesToDuration()
        tracks[ti].clips[loc.clipIndex].clampFadesToDuration()

        let rippleDelta = (clip.startFrame + newDuration) - oldEnd
        if ripple, rippleDelta != 0 {
            let chainIds = tracks[ti].contiguousClipIds(fromEnd: oldEnd, excludeId: clip.id)
            for ci in tracks[ti].clips.indices where chainIds.contains(tracks[ti].clips[ci].id) {
                tracks[ti].clips[ci].startFrame += rippleDelta
            }
        }
        tracks[ti].clips.sort { $0.startFrame < $1.startFrame }
    }

    /// Changes the speed of `ids` and their linked partners. Returns the retimed ids; refuses multicam clips.
    @discardableResult
    public mutating func setSpeed(_ newSpeed: Double, clipIds ids: [String], ripple: Bool = true) -> [String] {
        let targets = speedEditTargetIds(for: ids).filter { clip(id: $0).map { $0.supportsRetiming && $0.speed != newSpeed } ?? false }
        guard retimeRefusal(clipIds: targets) == nil else { return [] }
        for id in targets { retimeClip(id: id, newSpeed: newSpeed, ripple: ripple) }
        return targets
    }

    /// Sets or clears the speed ramp on `ids` and their linked partners; the clips keep their length. Returns the changed ids.
    @discardableResult
    public mutating func setSpeedCurve(_ curve: SpeedCurve?, clipIds ids: [String]) -> [String] {
        let targets = speedEditTargetIds(for: ids).filter { clip(id: $0)?.supportsRetiming == true }
        guard !targets.isEmpty, retimeRefusal(clipIds: targets) == nil else { return [] }
        for id in targets { modifyClip(id: id) { $0.speedCurve = curve } }
        return targets
    }
}
