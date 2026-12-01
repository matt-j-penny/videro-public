import Foundation
extension EditorViewModel {
    func timelineMarker(id: String) -> TimelineMarker? {
        timeline.markers.first { $0.id == id }
    }

    func displayedTimelineMarkers(preview: TimelineMarker? = nil) -> [TimelineMarker] {
        timeline.markers
            .map { $0.id == preview?.id ? preview ?? $0 : $0 }
            .filter(\.showsOnTimeline)
            .sorted(by: TimelineMarker.displayOrder)
    }
    func timelineMarkerSnapFrames(excludingMarkerIds: Set<String> = []) -> [Int] {
        let frames = displayedTimelineMarkers()
            .filter { !excludingMarkerIds.contains($0.id) }
            .flatMap(\.snapFrames)
        return Set(frames).sorted()
    }

    @discardableResult
    func addTimelineMarkerAtSelection() -> TimelineMarker? {
        guard case .timeline = activePreviewTab else {
            refuseWithToast(L10n.string("Select the timeline to add a marker."))
            return nil
        }
        let range = validSelectedTimelineRange
        let marker = TimelineMarker(
            name: "",
            startFrame: range?.startFrame ?? activeFrame,
            durationFrames: range.map { $0.endFrame - $0.startFrame } ?? 0
        )
        do {
            let created = try changeTimelineMarkers(
                creates: [marker],
                actionName: "Add Marker"
            ).created.first
            selectedTimelineMarkerIds = Set(created.map { [$0.id] } ?? [])
            selectedClipIds.removeAll()
            selectedGap = nil
            selectedTimelineRange = nil
            if let id = created?.id { onPresentTimelineMarkerEditor?(id) }
            return created
        } catch {
            refuseWithToast(L10n.string("Couldn't add marker."))
            return nil
        }
    }

    @discardableResult
    func changeTimelineMarkers(
        creates: [TimelineMarker] = [],
        updates: [TimelineMarker] = [],
        deleteIds: [String] = [],
        actionName: String
    ) throws -> TimelineMarkerChangeReceipt {
        let before = timeline.markers
        var next = timeline
        let receipt = try next.changeMarkers(
            creates: creates, updates: updates, deleteIds: deleteIds,
            defaultName: { L10n.string("Marker \($0)") }
        )
        let affectedIds = Set(deleteIds).union(updates.map(\.id))
        if let preview = timelineMarkerPreview, affectedIds.contains(preview.id) {
            timelineMarkerPreview = nil
        }
        guard !receipt.isEmpty else { return receipt }
        timeline.markers = next.markers
        registerTimelineMarkerSwap(undoMarkers: before, redoMarkers: next.markers, actionName: actionName)
        selectedTimelineMarkerIds.subtract(deleteIds)
        return receipt
    }

    func deleteSelectedTimelineMarker() {
        guard !selectedTimelineMarkerIds.isEmpty else { return }
        do {
            _ = try changeTimelineMarkers(
                deleteIds: Array(selectedTimelineMarkerIds),
                actionName: selectedTimelineMarkerIds.count == 1 ? "Delete Marker" : "Delete Markers"
            )
        } catch {
            refuseWithToast(L10n.string("Couldn't delete marker."))
        }
    }

    private func registerTimelineMarkerSwap(
        undoMarkers: [TimelineMarker],
        redoMarkers: [TimelineMarker],
        actionName: String
    ) {
        registerTimelineUndo(actionName) { vm in
            vm.timelineMarkerPreview = nil
            vm.timeline.markers = undoMarkers
            vm.selectedTimelineMarkerIds.formIntersection(undoMarkers.map(\.id))
            vm.registerTimelineMarkerSwap(
                undoMarkers: redoMarkers, redoMarkers: undoMarkers,
                actionName: actionName
            )
        }
    }
}
