import Foundation

/// Nested timelines: eligibility, carrier insertion, and decompose.
extension EditorViewModel {

    func wouldCreateNestCycle(nesting childId: String, into hostId: String) -> Bool {
        Timeline.nestingCreatesCycle(child: childId, host: hostId, resolve: timeline(for:))
    }

    func isVisibleFromActive(_ id: String) -> Bool {
        id == activeTimelineId
            || timeline.reachableTimelines(resolve: timeline(for:)).contains { $0.id == id }
    }

    /// Why `childId` can't nest into the active timeline, or nil if it can.
    func nestBlockReason(childId: String) -> String? {
        guard let child = timeline(for: childId) else { return nil }
        return timeline.nestRefusal(for: child, resolve: timeline(for:))
    }

    /// Drops `childId` into the active timeline as a single nested clip.
    @discardableResult
    func nestTimeline(_ childId: String, cursor: TrackDropTarget, atFrame frame: Int) -> Bool {
        guard let child = timeline(for: childId) else { return false }
        if let reason = nestBlockReason(childId: childId) {
            mediaPanelToast = MediaPanelToast(message: reason)
            return false
        }

        let duration = child.totalFrames
        let startFrame = max(0, frame)

        withTimelineSwap(actionName: "Nest Timeline") {
            var videoTarget = cursor
            if case .existingTrack(let idx) = cursor,
               !(timeline.tracks.indices.contains(idx) && timeline.tracks[idx].type == .video) {
                videoTarget = .newTrackAt(0)
            }
            let videoIdx = materializeTrackIndex(target: videoTarget, type: .video)
            let audioIdx = child.hasAudioClips ? resolveOrCreateAudioTrack(startFrame: startFrame, duration: duration) : nil
            timeline.insertNestCarriers(for: child, start: startFrame, duration: duration, videoIndex: videoIdx, audioIndex: audioIdx)
        }
        return true
    }

    func nestSelectedClips() {
        let ids = selectedClipIds
        var next = timeline
        guard let nest = next.nestClips(ids: ids, childName: uniqueName({ "Nest \($0)" }, startingAt: 1)) else { return }

        undo.perform("Nest Clips") {
            timelines.append(nest.child)
            registerRemoveUndo(for: nest.child.id, actionName: "Nest Clips")
            selectedClipIds = []
            withTimelineSwap(actionName: "Nest Clips") { timeline = next }
            selectedClipIds = nest.carrierIds
            openTimelineIds.append(nest.child.id)
            timelineTabRenameRequest = nest.child.id
            timelineTabBarExpandedOverride = true
        }
    }

    /// Replaces a nest clip (and its linked audio) with the child's clips remapped in place
    func decomposeNest(clipId: String) {
        guard let loc = findClip(id: clipId) else { return }
        let clicked = timeline.tracks[loc.trackIndex].clips[loc.clipIndex]
        guard clicked.sourceClipType == .sequence, let child = timeline(for: clicked.mediaRef) else { return }

        var videoCarrier: Clip?
        var audioCarrier: Clip?
        let group = expandToLinkGroup([clicked.id])
        for id in group {
            guard let l = findClip(id: id) else { continue }
            let c = timeline.tracks[l.trackIndex].clips[l.clipIndex]
            guard c.sourceClipType == .sequence, c.mediaRef == clicked.mediaRef else { continue }
            if c.mediaType == .audio { audioCarrier = c } else { videoCarrier = c }
        }
        selectedClipIds.subtract(group)

        var groups: [String: String] = [:]
        func freshen(_ clip: Clip, volumeScale: Double = 1) -> Clip {
            var c = clip
            c.freshenIds(groups: &groups)
            c.volume *= volumeScale
            return c
        }

        // Top lane reuses the carrier's track; later lanes reuse free-span tracks below before inserting new ones.
        func place(lanes: [[Clip]], carrier: Clip, type: ClipType, volumeScale: Double) {
            guard let l = findClip(id: carrier.id) else { return }
            let span = carrier.startFrame..<carrier.endFrame
            timeline.tracks[l.trackIndex].clips.remove(at: l.clipIndex)
            var idx = l.trackIndex
            for lane in lanes {
                let free = timeline.tracks.indices.contains(idx)
                    && timeline.tracks[idx].type == type
                    && !timeline.tracks[idx].clips.contains { $0.startFrame < span.upperBound && $0.endFrame > span.lowerBound }
                if !free { idx = insertTrack(at: idx, type: type) }
                timeline.tracks[idx].clips.append(contentsOf: lane.map { freshen($0, volumeScale: volumeScale) })
                sortClips(trackIndex: idx)
                idx += 1
            }
        }

        withTimelineSwap(actionName: "Decompose Nested Timeline") {
            if let carrier = videoCarrier {
                let lanes = NestFlattener.flatten(carrier: carrier, child: child, visual: true).videoTracks
                place(lanes: lanes, carrier: carrier, type: .video, volumeScale: 1)
            }
            if let carrier = audioCarrier {
                let lanes = NestFlattener.flatten(carrier: carrier, child: child, visual: false).audioTracks
                place(lanes: lanes, carrier: carrier, type: .audio, volumeScale: carrier.volume)
            }
            pruneEmptyTracks()
        }

        if videoCarrier.map({ carrierHasGroupLook($0, child: child) }) == true
            || audioCarrier.map({ $0.fadeInFrames > 0 || $0.fadeOutFrames > 0 || $0.volumeTrack != nil }) == true {
            mediaPanelToast = MediaPanelToast(message: L10n.string("Nest settings discarded. Undo to restore."))
        }
    }

    /// Group-level looks that have no per-clip equivalent after decompose.
    private func carrierHasGroupLook(_ clip: Clip, child: Timeline) -> Bool {
        clip.opacity != 1 || clip.crop != Crop() || clip.edgeRounding != 0 || clip.edgeSoftness != 0
            || clip.effects?.isEmpty == false
            || clip.fadeInFrames > 0 || clip.fadeOutFrames > 0 || clip.blendMode != nil
            || clip.opacityTrack != nil || clip.positionTrack != nil || clip.scaleTrack != nil
            || clip.rotationTrack != nil || clip.cropTrack != nil
            || clip.transform != fitTransform(sourceWidth: child.width, sourceHeight: child.height)
    }
}
