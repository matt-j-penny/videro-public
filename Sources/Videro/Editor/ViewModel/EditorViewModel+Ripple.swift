import AppKit

/// Ripple editing syncs trims, deletes, and inserts across tracks.
extension EditorViewModel {

    // MARK: - Public API

    /// Trim clips as a batch, keeping linked clips trimmed together.
    func trimClips(_ edits: [(clipId: String, trimStartFrame: Int, trimEndFrame: Int)]) {
        guard !edits.isEmpty else { return }
        let batchIds = Set(edits.map(\.clipId))
        undo.perform(edits.count == 1 ? "Trim Clip" : "Trim Clips") {
            for e in edits {
                trimClipInternal(clipId: e.clipId, trimStartFrame: e.trimStartFrame, trimEndFrame: e.trimEndFrame, protecting: batchIds)
            }
        }
    }

    /// Plans a non-destructive ripple trim, capped by the strictest linked or sync-locked constraint
    func planRippleTrim(clipId: String, edge: TrimEdge, deltaFrames: Int, propagateToLinked: Bool) -> RippleTrimPlan? {
        timeline.planRippleTrim(clipId: clipId, edge: edge, deltaFrames: deltaFrames, propagateToLinked: propagateToLinked, groups: multicamGroups)
    }

    /// Ripple trim: resize a clip from the dragged edge and shift every clip after it
    func rippleTrimClip(clipId: String, edge: TrimEdge, deltaFrames: Int, propagateToLinked: Bool) {
        if let reason = timeline.rippleTrimRefusal(clipId: clipId, edge: edge, propagateToLinked: propagateToLinked, groups: multicamGroups) {
            refuseRipple(reason: reason)
            return
        }
        guard let plan = planRippleTrim(clipId: clipId, edge: edge, deltaFrames: deltaFrames, propagateToLinked: propagateToLinked) else { return }
        let markersBefore = timeline.markers
        withTimelineSwap(actionName: "Ripple Trim") {
            timeline.applyRippleTrim(plan, leadClipId: clipId, ripplingMarkers: rippleTimelineMarkers)
        }
        if timeline.markers != markersBefore { timelineMarkerPreview = nil }
    }

    func rippleTrimTargets(clipId: String, edge: TrimEdge, propagateToLinked: Bool) -> [Clip] {
        timeline.rippleTrimTargets(clipId: clipId, edge: edge, propagateToLinked: propagateToLinked)
    }

    /// Ripple delete: remove selected clips and shift sync-locked tracks to keep them aligned.
    func rippleDeleteSelectedClips() {
        let ids = selectedClipIds
        guard !ids.isEmpty else { return }
        var next = timeline
        switch next.rippleDeleteClips(ids: ids, ripplingMarkers: rippleTimelineMarkers, groups: multicamGroups) {
        case .refused(let reason):
            refuseRipple(reason: reason)
        case .nothingToDelete:
            return
        case .deleted:
            if next.markers != timeline.markers { timelineMarkerPreview = nil }
            selectedClipIds.subtract(ids)
            withTimelineSwap(actionName: "Ripple Delete", refreshVisuals: false) { timeline = next }
        }
    }

    @discardableResult
    func applyShifts(_ shifts: [ClipShift]) -> Int {
        timeline.applyShifts(shifts)
    }

    private func applyRippledMarkers(_ next: [TimelineMarker]) {
        guard rippleTimelineMarkers, next != timeline.markers else { return }
        timeline.markers = next
        timelineMarkerPreview = nil
    }

    /// Ripple-delete timeline-frame `ranges` anchored to `anchorClipId`
    func rippleDeleteRanges(anchorClipId: String, ranges: [FrameRange]) -> RippleRangesOutcome {
        guard let anchorLoc = findClip(id: anchorClipId) else {
            return .refused("Clip not found: \(anchorClipId)")
        }
        return rippleDeleteRangesOnTrack(trackIndex: anchorLoc.trackIndex, ranges: ranges)
    }

    /// Ripple-deletes frame ranges on a track, including linked and sync-locked tracks. Tracks in `ignoreSyncLockTrackIndices` are unlocked for this call.
    func rippleDeleteRangesOnTrack(trackIndex: Int, ranges: [FrameRange], ignoreSyncLockTrackIndices: Set<Int> = []) -> RippleRangesOutcome {
        var next = timeline
        let outcome = next.rippleDeleteRanges(
            onTrack: trackIndex,
            ranges: ranges,
            ignoringSyncLockOf: ignoreSyncLockTrackIndices,
            ripplingMarkers: rippleTimelineMarkers,
            multicamGroups: multicamGroups
        )
        switch outcome {
        case .refused(let reason):
            mediaPanelToast = MediaPanelToast(stringLiteral: reason)
        case .ok:
            if next.markers != timeline.markers { timelineMarkerPreview = nil }
            withTimelineSwap(actionName: "Ripple Delete") { timeline = next }
            pruneStaleSelection()
        }
        return outcome
    }

    func rippleDeleteSelectedGap() {
        guard let gap = selectedGap else { return }
        rippleDelete(gap: gap)
    }

    func rippleDeleteGapRefusal(_ gap: GapSelection) -> String? {
        timeline.rippleDeleteGapRefusal(gap, groups: multicamGroups)
    }

    func rippleDelete(gap: GapSelection) {
        var next = timeline
        switch next.rippleDeleteGap(gap, ripplingMarkers: rippleTimelineMarkers, groups: multicamGroups) {
        case .refused(let reason):
            refuseRipple(reason: reason)
            return
        case .nothingToDelete:
            break
        case .deleted:
            if next.markers != timeline.markers { timelineMarkerPreview = nil }
            withTimelineSwap(actionName: "Ripple Delete") { timeline = next }
        }
        selectedGap = nil
    }

    /// Ripple insert: add clips at `atFrame` and push everything past it right by the
    /// insertion's duration on the target track and every sync-locked track.
    @discardableResult
    func rippleInsertClips(assets: [MediaAsset], trackIndex: Int, atFrame: Int, segments: [String: ClosedRange<Double>] = [:]) -> [String] {
        guard timeline.tracks.indices.contains(trackIndex) else { return [] }
        if let reason = multicamManualRippleViolation(shiftingTrackIds: timeline.rippleInsertShiftingTrackIds(trackIndex: trackIndex), atFrame: atFrame) {
            refuseRipple(reason: reason)
            return []
        }
        var created: [String] = []
        withTimelineSwap(actionName: "Ripple Insert Clips") {
            let totalPush = assets.reduce(0) { $0 + clipDurationFrames(for: $1, segment: segments[$1.id]) }

            for ti in timeline.tracks.indices where ti == trackIndex || timeline.tracks[ti].syncLocked {
                applyShifts(RippleEngine.computeRipplePush(
                    clips: timeline.tracks[ti].clips,
                    insertFrame: atFrame,
                    pushAmount: totalPush
                ))
            }
            applyRippledMarkers(RippleEngine.rippleMarkers(timeline.markers, openingAt: atFrame, by: totalPush))
            created = createClips(from: assets, trackIndex: trackIndex, startFrame: atFrame, segments: segments)
            sortClips(trackIndex: trackIndex)
        }
        return created
    }

    struct RippleInsertPreviewPlan: Equatable {
        let gapRangesByTrackIndex: [Int: FrameRange]
        let newTrackGapRangesByTarget: [TrackDropTarget: FrameRange]
        let shiftDeltasByClipId: [String: Int]
    }

    func planRippleInsertPreview(dropPlan plan: DropPlan, atFrame: Int) -> RippleInsertPreviewPlan? {
        var gapLengthsByTrackIndex: [Int: Int] = [:]
        var newTrackGapLengthsByTarget: [TrackDropTarget: Int] = [:]
        var shiftDeltasByClipId: [String: Int] = [:]

        func currentTrackIndex(for target: TrackDropTarget, shiftedBy visualTarget: TrackDropTarget?) -> Int? {
            guard case .existingTrack(var index) = target else { return nil }
            if case .newTrackAt(let visualInsertIndex) = visualTarget,
               index > visualInsertIndex {
                index -= 1
            }
            return timeline.tracks.indices.contains(index) ? index : nil
        }

        func affectedTrackIndexes(for target: TrackDropTarget, shiftedBy visualTarget: TrackDropTarget?) -> Set<Int> {
            var indexes = Set(timeline.tracks.indices.filter { timeline.tracks[$0].syncLocked })
            if let index = currentTrackIndex(for: target, shiftedBy: visualTarget) {
                indexes.insert(index)
            }
            return indexes
        }

        func addPush(target: TrackDropTarget?, shiftedBy visualTarget: TrackDropTarget?, pushAmount: Int) {
            guard let target, pushAmount > 0 else { return }
            if case .newTrackAt = target {
                newTrackGapLengthsByTarget[target, default: 0] += pushAmount
            }
            for trackIndex in affectedTrackIndexes(for: target, shiftedBy: visualTarget) {
                let clips = timeline.tracks[trackIndex].clips
                let startFramesByClipId = Dictionary(uniqueKeysWithValues: clips.map { ($0.id, $0.startFrame) })
                let shifts = RippleEngine.computeRipplePush(clips: clips, insertFrame: atFrame, pushAmount: pushAmount)
                for shift in shifts {
                    guard let originalStartFrame = startFramesByClipId[shift.clipId] else { continue }
                    shiftDeltasByClipId[shift.clipId, default: 0] += shift.newStartFrame - originalStartFrame
                }
                gapLengthsByTrackIndex[trackIndex, default: 0] += pushAmount
            }
        }

        addPush(target: plan.visualTarget, shiftedBy: nil, pushAmount: plan.visualDurationFrames)
        addPush(target: audioTargetAfterVisualInsertion(plan: plan), shiftedBy: plan.visualTarget, pushAmount: plan.audioOnlyDurationFrames)

        guard !gapLengthsByTrackIndex.isEmpty || !newTrackGapLengthsByTarget.isEmpty || !shiftDeltasByClipId.isEmpty else { return nil }
        let gapRangesByTrackIndex = gapLengthsByTrackIndex.mapValues {
            FrameRange(start: atFrame, end: atFrame + $0)
        }
        let newTrackGapRangesByTarget = newTrackGapLengthsByTarget.mapValues {
            FrameRange(start: atFrame, end: atFrame + $0)
        }
        return RippleInsertPreviewPlan(
            gapRangesByTrackIndex: gapRangesByTrackIndex,
            newTrackGapRangesByTarget: newTrackGapRangesByTarget,
            shiftDeltasByClipId: shiftDeltasByClipId
        )
    }

    // MARK: - Internal

    fileprivate func trimClipInternal(clipId: String, trimStartFrame: Int, trimEndFrame: Int, protecting: Set<String> = []) {
        let before = timeline
        timeline.trimClip(id: clipId, trimStartFrame: trimStartFrame, trimEndFrame: trimEndFrame, protecting: protecting)
        guard timeline != before else { return }
        pruneStaleSelection()
        undo.perform("Trim Clip") {
            registerTimelineSwap(undoState: before, redoState: timeline, actionName: "Trim Clip")
        }
        notifyTimelineChanged()
    }

    // MARK: - Validation

    /// Refuse a ripple edit: beep + log.
    func refuseRipple(reason: String) {
        mediaPanelToast = MediaPanelToast(stringLiteral: reason)
        NSSound.beep()
        Log.editor.notice("ripple blocked: \(reason)")
    }

    // MARK: - Multicam atomicity

    func multicamManualRippleViolation(shiftingTrackIds: Set<String>, atFrame frame: Int) -> String? {
        timeline.multicamManualRippleViolation(shiftingTrackIds: shiftingTrackIds, atFrame: frame, groups: multicamGroups)
    }

    func multicamAtomicityViolation(shiftingTrackIds: Set<String>) -> String? {
        timeline.multicamAtomicityViolation(shiftingTrackIds: shiftingTrackIds, groups: multicamGroups)
    }
}
