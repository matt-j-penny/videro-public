import Foundation

/// A marker request run and the Agent stream applying it.
struct MarkerRequestStream: Equatable {
    let run: MarkerRequestRun
    let streamGeneration: Int
}

extension EditorViewModel {
    var isApplyingMarkerRequests: Bool {
        guard let markerRequestStream else { return false }
        return agentService.isStreaming && agentService.streamGeneration == markerRequestStream.streamGeneration
    }

    var markerRequestProgress: Double {
        markerRequestStream?.run.progress(in: timeline.markers) ?? 0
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
        markerRequestStream = MarkerRequestStream(
            run: MarkerRequestRun(markerIDs: Set(requests.map(\.id))),
            streamGeneration: agentService.streamGeneration
        )
    }
}
