extension EditorViewModel {
    enum SelectForwardScope {
        case track
        case allTracks
    }

    func selectPreviewClip(_ clipId: String) {
        selectedGap = nil
        selectedTimelineMarkerIds = []
        guard !selectedClipIds.contains(clipId) else { return }
        selectedClipIds = expandToLinkGroup([clipId])
    }

    func selectForwardFromCurrentSelection(scope: SelectForwardScope) {
        guard let anchorId = forwardSelectionAnchorId() else { return }
        selectForward(from: anchorId, scope: scope)
    }

    func selectForward(from clipId: String, scope: SelectForwardScope) {
        guard timeline.location(ofClip: clipId) != nil else { return }
        selectedClipIds = timeline.forwardSelection(from: clipId, allTracks: scope == .allTracks)
        selectedGap = nil
        selectedTimelineRange = nil
        selectedTimelineMarkerIds = []
    }

    private func forwardSelectionAnchorId() -> String? {
        timeline.forwardSelectionAnchor(in: selectedClipIds)
    }
}
