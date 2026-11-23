import Foundation

/// One pass of the Agent over the open marker comments.
struct MarkerRequestRun: Equatable {
    let markerIDs: Set<String>
    let streamGeneration: Int

    /// Markers whose comment asks for something and is still waiting for work.
    static func requests(in markers: [TimelineMarker]) -> [TimelineMarker] {
        markers
            .filter { $0.status == .open && !$0.comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.startFrame < $1.startFrame }
    }

    /// Share of this run's markers that are no longer open; a deleted marker counts as done.
    func progress(in markers: [TimelineMarker]) -> Double {
        guard !markerIDs.isEmpty else { return 1 }
        let stillOpen = markers.count { markerIDs.contains($0.id) && $0.status == .open }
        return Double(markerIDs.count - stillOpen) / Double(markerIDs.count)
    }

    static func prompt(for requests: [TimelineMarker]) -> String {
        let list = requests.map { marker in
            let span = marker.isRange ? "frames \(marker.startFrame)–\(marker.endFrame)" : "frame \(marker.startFrame)"
            return "- markerId \(marker.id) (\(marker.name), \(span)): \(marker.comment)"
        }.joined(separator: "\n")
        return """
        Apply the changes requested in these timeline markers. Work through them one at a time, in order. \
        For each marker: make the edit its comment asks for at that point in the timeline, check the result, \
        then set that marker's status to review with manage_markers before starting the next one. \
        If a request is unclear or can't be done, leave that marker open and say why at the end.

        \(list)
        """
    }
}

extension EditorViewModel {
    var isApplyingMarkerRequests: Bool {
        guard let run = markerRequestRun else { return false }
        return agentService.isStreaming && agentService.streamGeneration == run.streamGeneration
    }

    var markerRequestProgress: Double {
        markerRequestRun?.progress(in: timeline.markers) ?? 0
    }

    func applyMarkerRequests() {
        guard !agentService.isStreaming else { return }
        let requests = MarkerRequestRun.requests(in: timeline.markers)
        guard !requests.isEmpty else {
            refuseWithToast(L10n.string("No open markers with a comment to apply."))
            return
        }
        agentPanelVisible = true
        agentService.newChat()
        let generation = agentService.streamGeneration
        agentService.send(text: MarkerRequestRun.prompt(for: requests), mentions: [])
        // The chat shows why when no model is connected and nothing starts.
        guard agentService.streamGeneration != generation else { return }
        markerRequestRun = MarkerRequestRun(
            markerIDs: Set(requests.map(\.id)),
            streamGeneration: agentService.streamGeneration
        )
    }
}
