import Foundation

extension EditorViewModel {

    var canPasteClips: Bool { !clipClipboard.isEmpty }

    /// Snapshot the current selection into `clipClipboard`
    func copySelectedClipsToClipboard() {
        let entries = timeline.clipboardEntries(for: selectedClipIds)
        guard !entries.isEmpty else { return }
        clipClipboard = entries
    }

    /// Keyboard paste: lands at the playhead
    func pasteClipsAtPlayhead() {
        guard let destTrack = timeline.pasteTrackIndex(for: clipClipboard) else { return }
        pasteClips(atTrack: destTrack, atFrame: activeFrame)
    }

    /// Paste the clipboard at (trackIndex, startFrame) -> mouse pointer position
    func pasteClips(atTrack trackIndex: Int, atFrame startFrame: Int) {
        guard !clipClipboard.isEmpty else { return }
        let paste = timeline.pastePlacements(clipClipboard, trackIndex: trackIndex, startFrame: startFrame, resolve: timeline(for:))
        for clip in paste.refusedNests {
            mediaPanelToast = MediaPanelToast(message: L10n.string("Can't paste \"\(clipDisplayLabel(for: clip))\" here — it would nest this timeline inside itself."))
        }
        cloneClips(paste.placements, actionName: paste.placements.count == 1 ? "Paste Clip" : "Paste Clips")
    }

    /// Option+drag landing: put a copy at the drop target
    func duplicateClipsToPositions(_ moves: [(clipId: String, toTrack: Int, toFrame: Int)]) {
        let placements = timeline.duplicatePlacements(moves)
        cloneClips(placements, actionName: placements.count == 1 ? "Duplicate Clip" : "Duplicate Clips")
    }

    private func cloneClips(_ placements: [ClipClonePlacement], actionName: String) {
        guard !placements.isEmpty else { return }
        var newIds: [String] = []
        withTimelineSwap(actionName: actionName) {
            newIds = timeline.cloneClips(placements)
        }
        if !newIds.isEmpty {
            selectedClipIds = Set(newIds)
        }
    }
}
