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
        var next = timeline
        guard let result = next.decomposeNest(clipId: clipId, resolve: timeline(for:)) else { return }
        selectedClipIds.subtract(expandToLinkGroup([clipId]))
        withTimelineSwap(actionName: "Decompose Nested Timeline") { timeline = next }
        if result.discardedCarrierSettings {
            mediaPanelToast = MediaPanelToast(message: L10n.string("Nest settings discarded. Undo to restore."))
        }
    }
}
