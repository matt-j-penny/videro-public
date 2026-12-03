import Foundation

extension Timeline {
    /// How deep nested timelines render and export; deeper nests are dropped.
    public static let maxNestDepth = 8

    /// Whether nesting `childId` into `hostId` would make a timeline contain itself.
    public static func nestingCreatesCycle(child childId: String, host hostId: String, resolve: (String) -> Timeline?) -> Bool {
        if childId == hostId { return true }
        guard let child = resolve(childId) else { return false }
        return child.reachableTimelines(resolve: resolve).contains { $0.id == hostId }
    }

    /// Why `child` can't nest into this timeline, or nil if it can.
    public func nestRefusal(for child: Timeline, resolve: (String) -> Timeline?) -> String? {
        if child.totalFrames == 0 {
            return "\"\(child.name)\" is empty. Add clips before nesting it."
        }
        if Self.nestingCreatesCycle(child: child.id, host: id, resolve: resolve) {
            return "Can't nest \"\(child.name)\" — it would contain itself."
        }
        return nil
    }
}

/// What Decompose Nested Timeline did.
public struct NestDecomposition: Sendable, Equatable {
    /// The child clips now on this timeline.
    public let clipIds: [String]
    /// A carrier had a look, fade or volume envelope with no per-clip equivalent, which decomposing dropped.
    public let discardedCarrierSettings: Bool
}

extension Timeline {
    /// Replaces nest clip `clipId` and its linked carrier with the child's clips remapped in place; nil when it isn't a nest.
    public mutating func decomposeNest(clipId: String, resolve: (String) -> Timeline?) -> NestDecomposition? {
        guard let clicked = clip(id: clipId), clicked.sourceClipType == .sequence, let child = resolve(clicked.mediaRef) else { return nil }

        var videoCarrier: Clip?
        var audioCarrier: Clip?
        for id in expandingToLinkGroups([clicked.id]) {
            guard let c = clip(id: id), c.sourceClipType == .sequence, c.mediaRef == clicked.mediaRef else { continue }
            if c.mediaType == .audio { audioCarrier = c } else { videoCarrier = c }
        }

        var groups: [String: String] = [:]
        var placedIds: [String] = []
        // Top lane reuses the carrier's track; later lanes reuse free-span tracks below before inserting new ones.
        func place(lanes: [[Clip]], carrier: Clip, type: ClipType, volumeScale: Double) {
            guard let loc = location(ofClip: carrier.id) else { return }
            let span = carrier.startFrame..<carrier.endFrame
            tracks[loc.trackIndex].clips.remove(at: loc.clipIndex)
            var index = loc.trackIndex
            for lane in lanes {
                let free = tracks.indices.contains(index)
                    && tracks[index].type == type
                    && !tracks[index].clips.contains { $0.startFrame < span.upperBound && $0.endFrame > span.lowerBound }
                if !free { index = insertTrack(Track(type: type), at: index) }
                for var clip in lane {
                    clip.freshenIds(groups: &groups)
                    clip.volume *= volumeScale
                    tracks[index].clips.append(clip)
                    placedIds.append(clip.id)
                }
                tracks[index].clips.sort { $0.startFrame < $1.startFrame }
                index += 1
            }
        }

        if let carrier = videoCarrier {
            place(lanes: NestFlattener.flatten(carrier: carrier, child: child, visual: true).videoTracks,
                  carrier: carrier, type: .video, volumeScale: 1)
        }
        if let carrier = audioCarrier {
            place(lanes: NestFlattener.flatten(carrier: carrier, child: child, visual: false).audioTracks,
                  carrier: carrier, type: .audio, volumeScale: carrier.volume)
        }
        pruneEmptyTracks()

        let discarded = videoCarrier.map { hasGroupLook($0, child: child) } == true
            || audioCarrier.map { $0.fadeInFrames > 0 || $0.fadeOutFrames > 0 || $0.volumeTrack != nil } == true
        return NestDecomposition(clipIds: placedIds, discardedCarrierSettings: discarded)
    }

    /// Group-level looks that have no per-clip equivalent after decompose.
    private func hasGroupLook(_ clip: Clip, child: Timeline) -> Bool {
        clip.opacity != 1 || clip.crop != Crop() || clip.edgeRounding != 0 || clip.edgeSoftness != 0
            || clip.effects?.isEmpty == false
            || clip.fadeInFrames > 0 || clip.fadeOutFrames > 0 || clip.blendMode != nil
            || clip.opacityTrack != nil || clip.positionTrack != nil || clip.scaleTrack != nil
            || clip.rotationTrack != nil || clip.cropTrack != nil
            || clip.transform != Transform.fitting(sourceWidth: child.width, sourceHeight: child.height, canvasWidth: width, canvasHeight: height)
    }
}
