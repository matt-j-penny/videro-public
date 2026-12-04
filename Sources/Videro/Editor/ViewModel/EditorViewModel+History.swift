import Foundation

extension EditorViewModel {
    var historyState: HistoryState {
        HistoryState(timelines: timelines, multicamGroups: multicamGroups, storyboard: storyboard, media: mediaManifest)
    }

    func startHistory() {
        history.start(projectId: projectId, state: historyState)
    }

    func recordHistory(_ kind: HistoryEntry.Kind, action: String? = nil) {
        history.record(kind, action: action, state: historyState, timelineId: activeTimelineId)
    }

    /// Records anything changed since the last edit, then ends the log.
    func finishHistory() {
        recordHistory(.change)
        history.finish()
    }
}
