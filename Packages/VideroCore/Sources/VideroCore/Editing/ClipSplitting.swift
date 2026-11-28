import Foundation

extension Clip {
    /// The two halves of splitting at timeline frame `atFrame`; nil unless the frame is strictly inside the clip.
    public func splitHalves(atFrame: Int) -> (left: Clip, right: Clip)? {
        guard atFrame > startFrame && atFrame < endFrame else { return nil }
        let splitOffset = atFrame - startFrame
        var leftSource = Int((Double(splitOffset) * speed).rounded())
        var rightSource = Int((Double(durationFrames - splitOffset) * speed).rounded())
        // A ramped clip plays its source unevenly, so each half takes its own share and its own average speed.
        var rampHalves: (left: (speed: Double, curve: SpeedCurve?), right: (speed: Double, curve: SpeedCurve?))?
        if let curve = speedCurve {
            let total = Double(durationFrames) * speed
            let played = sourceFramesPlayed(atTimelineOffset: Double(splitOffset))
            leftSource = Int(played.rounded())
            rightSource = Int((total - played).rounded())
            let u = Double(splitOffset) / Double(durationFrames)
            rampHalves = (
                (played / Double(splitOffset), curve.slice(from: 0, to: u)),
                ((total - played) / Double(durationFrames - splitOffset), curve.slice(from: u, to: 1))
            )
        }

        var left = self
        left.durationFrames = splitOffset
        left.trimEndFrame = trimEndFrame + rightSource
        left.fadeOutFrames = 0

        var right = self
        right.id = UUID().uuidString
        right.startFrame = atFrame
        right.durationFrames = durationFrames - splitOffset
        right.trimStartFrame = trimStartFrame + leftSource
        right.fadeInFrames = 0
        if let rampHalves {
            (left.speed, left.speedCurve) = rampHalves.left
            (right.speed, right.speedCurve) = rampHalves.right
        }

        (left.opacityTrack, right.opacityTrack) = KeyframeTrack.split(opacityTrack, at: splitOffset, fallback: opacity)
        (left.volumeTrack, right.volumeTrack) = KeyframeTrack.split(volumeTrack, at: splitOffset, fallback: volume)
        (left.positionTrack, right.positionTrack) = KeyframeTrack.split(positionTrack, at: splitOffset, fallback: AnimPair(a: 0, b: 0))
        (left.scaleTrack, right.scaleTrack) = KeyframeTrack.split(scaleTrack, at: splitOffset, fallback: AnimPair(a: 1, b: 1))
        (left.rotationTrack, right.rotationTrack) = KeyframeTrack.split(rotationTrack, at: splitOffset, fallback: 0)
        (left.cropTrack, right.cropTrack) = KeyframeTrack.split(cropTrack, at: splitOffset, fallback: crop)
        let blurTracks = KeyframeTrack.split(blurKeyframeTrack, at: splitOffset, fallback: staticBlurRadius)
        left.setBlurKeyframeTrack(blurTracks.left)
        right.setBlurKeyframeTrack(blurTracks.right)
        left.clampFadesToDuration()
        right.clampFadesToDuration()
        return (left, right)
    }
}

extension KeyframeTrack where Value: KeyframeInterpolatable {
    /// Splits `track` at clip offset `splitOffset`, keeping both sides continuous. An inactive track goes to both sides.
    public static func split(
        _ track: KeyframeTrack?, at splitOffset: Int, fallback: Value
    ) -> (left: KeyframeTrack?, right: KeyframeTrack?) {
        guard let track, track.isActive else { return (track, track) }
        let boundary = track.sample(at: splitOffset, fallback: fallback)

        var leftKeyframes = track.keyframes.filter { $0.frame <= splitOffset }
        if leftKeyframes.last?.frame != splitOffset {
            leftKeyframes.append(Keyframe(frame: splitOffset, value: boundary))
        }
        return (
            leftKeyframes.isEmpty ? nil : KeyframeTrack(keyframes: leftKeyframes),
            track.rebased(by: splitOffset, fallback: fallback)
        )
    }
}

extension Timeline {
    public func location(ofClip id: String) -> ClipLocation? {
        for ti in tracks.indices {
            if let ci = tracks[ti].clips.firstIndex(where: { $0.id == id }) {
                return ClipLocation(trackIndex: ti, clipIndex: ci)
            }
        }
        return nil
    }

    /// Ids of clips sharing `clipId`'s link group, excluding `clipId`, in track order.
    public func linkedPartnerIds(of clipId: String) -> [String] {
        guard let groupId = location(ofClip: clipId).map({ tracks[$0.trackIndex].clips[$0.clipIndex].linkGroupId }) ?? nil else {
            return []
        }
        return tracks.flatMap { $0.clips }.filter { $0.linkGroupId == groupId && $0.id != clipId }.map(\.id)
    }

    /// Splits the clip under each point and its linked partners. Right halves of a linked group form a new group;
    /// a lone right half is unlinked. Returns the right-half ids.
    @discardableResult
    public mutating func splitClips(at points: [(trackIndex: Int, atFrame: Int)]) -> [String] {
        var rightIds: [String] = []
        for point in points {
            guard tracks.indices.contains(point.trackIndex),
                  let clip = tracks[point.trackIndex].clips.first(where: {
                      point.atFrame > $0.startFrame && point.atFrame < $0.endFrame
                  })
            else { continue }
            rightIds.append(contentsOf: splitClipGroup(id: clip.id, atFrame: point.atFrame))
        }
        return rightIds
    }

    /// Splits clip `id` and its linked partners at `atFrame`; returns the right-half ids.
    @discardableResult
    public mutating func splitClipGroup(id: String, atFrame: Int) -> [String] {
        guard let loc = location(ofClip: id) else { return [] }
        let clip = tracks[loc.trackIndex].clips[loc.clipIndex]
        let groupIds: Set<String> = clip.linkGroupId != nil
            ? Set([clip.id] + linkedPartnerIds(of: clip.id))
            : [clip.id]
        let rights = Set(groupIds.compactMap { splitClip(id: $0, atFrame: atFrame) })
        if groupIds.count > 1 {
            let newGroup: String? = rights.count > 1 ? UUID().uuidString : nil
            for ti in tracks.indices {
                for ci in tracks[ti].clips.indices where rights.contains(tracks[ti].clips[ci].id) {
                    tracks[ti].clips[ci].linkGroupId = newGroup
                }
            }
        }
        return Array(rights)
    }

    private mutating func splitClip(id: String, atFrame: Int) -> String? {
        guard let loc = location(ofClip: id),
              let (left, right) = tracks[loc.trackIndex].clips[loc.clipIndex].splitHalves(atFrame: atFrame)
        else { return nil }
        tracks[loc.trackIndex].clips[loc.clipIndex] = left
        tracks[loc.trackIndex].clips.append(right)
        tracks[loc.trackIndex].clips.sort { $0.startFrame < $1.startFrame }
        return right.id
    }

    /// Removes the clips with `ids`; returns how many were removed.
    @discardableResult
    public mutating func removeClips(ids: Set<String>, pruningEmptyTracks: Bool = true) -> Int {
        var removed = 0
        for i in tracks.indices {
            let before = tracks[i].clips.count
            tracks[i].clips.removeAll { ids.contains($0.id) }
            removed += before - tracks[i].clips.count
        }
        if removed > 0, pruningEmptyTracks { pruneEmptyTracks() }
        return removed
    }

    public mutating func pruneEmptyTracks() {
        tracks.removeAll(where: \.clips.isEmpty)
    }
}
