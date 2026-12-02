import Foundation

// Armed swap session: pick a replacement source from the media panel for a clip, preserving its state.
extension EditorViewModel {
    var pendingSwapClip: Clip? {
        pendingSwapClipId.flatMap { clipFor(id: $0) }
    }

    var pendingSwapClipName: String? {
        pendingSwapClip.flatMap { clip in mediaAssets.first { $0.id == clip.mediaRef }?.name }
    }

    func beginMediaSwap(clipId: String) {
        guard let ids = try? mediaSwapTargetClipIds(for: clipId) else { return }
        pendingSwapTargetClipIds = ids
        pendingSwapClipId = clipId
        showMediaPanelMediaTab()
    }

    func cancelMediaSwap() {
        pendingSwapClipId = nil
        pendingSwapTargetClipIds = []
    }

    func isAssetCompatibleWithPendingSwap(_ asset: MediaAsset) -> Bool {
        guard let clipId = pendingSwapClipId else { return false }
        return (try? swapClipMedia(
            clipId: clipId,
            replacement: asset,
            targetClipIds: pendingSwapTargetClipIds,
            commit: false
        )) != nil
    }

    func completeMediaSwap(with asset: MediaAsset) {
        guard let clip = pendingSwapClip else {
            cancelMediaSwap()
            return
        }
        do {
            try swapClipMedia(clipId: clip.id, replacement: asset)
        } catch {
            mediaPanelToast = MediaPanelToast(message: L10n.string("This source can’t replace the clip."))
            return
        }
        cancelMediaSwap()
    }

    @discardableResult
    func swapClipMedia(
        clipId: String,
        replacement: MediaAsset,
        targetClipIds: [String]? = nil,
        commit: Bool = true
    ) throws -> ClipMediaSwapPlan {
        let plan = try timeline.mediaSwapPlan(clipId: clipId, replacement: MediaInfo(asset: replacement), targetClipIds: targetClipIds)
        if commit, plan.changed {
            replaceClipMediaRef(clipId: plan.clipId, newAssetId: plan.newMediaRef, trimEndFrames: plan.trimEndFrames)
        }
        return plan
    }

    private func mediaSwapTargetClipIds(for clipId: String) throws -> [String] {
        try timeline.mediaSwapTargetClipIds(for: clipId)
    }
}
