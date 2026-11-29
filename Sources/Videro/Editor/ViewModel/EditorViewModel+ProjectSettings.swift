import AppKit

/// Project-level timeline settings: FPS, resolution, and the mismatch dialog that
/// surfaces when an imported clip's settings differ from the timeline's.
extension EditorViewModel {

    private struct ProjectSettingsSnapshot: Equatable {
        let timelines: [Timeline]
        let currentFrame: Int
        let sourcePlayheadFrame: Int
        let liveViewStates: [String: TimelineViewState]
    }

    struct SettingsMismatch: Identifiable {
        let id = UUID()
        let clipFPS: Int
        let clipWidth: Int
        let clipHeight: Int
    }

    enum ProjectSettingsAction {
        case proceed
        case mismatch(clipFPS: Int, clipWidth: Int, clipHeight: Int)
    }

    func setOutputColorSpace(_ space: OutputColorSpace) {
        guard timeline.outputColorSpace != space else { return }
        withTimelineSwap(actionName: "Change Output Color Space", refreshVisuals: false) {
            timeline.outputColorSpace = space
        }
    }

    func applyTimelineSettings(fps: Int, width: Int, height: Int) {
        applyTimelineSettings(TimelineSettings(fps: fps, width: width, height: height))
    }

    func applyTimelineSettings(_ settings: TimelineSettings) {
        let before = projectSettingsSnapshot()
        var next = timelines
        let frameScale = next.applySettings(settings, activeTimelineId: activeTimelineId, sourceDimensions: sourceDimensions(for:))
        timelines = next
        if let scale = frameScale {
            currentFrame = Int((Double(currentFrame) * scale).rounded())
            sourcePlayheadFrame = Int((Double(sourcePlayheadFrame) * scale).rounded())
            liveViewStates = liveViewStates.mapValues { vs in
                var vs = vs
                vs.playheadFrame = Int((Double(vs.playheadFrame) * scale).rounded())
                return vs
            }
        }
        guard before != projectSettingsSnapshot() else { return }
        registerTimelineUndo("Change Project Settings") { $0.restoreProjectSettings(before) }
        notifyTimelineChanged()
    }

    private func projectSettingsSnapshot() -> ProjectSettingsSnapshot {
        projectSettingsSnapshot(timelineIds: Set(timelines.map(\.id)))
    }

    private func projectSettingsSnapshot(timelineIds: Set<String>) -> ProjectSettingsSnapshot {
        ProjectSettingsSnapshot(
            timelines: timelines.filter { timelineIds.contains($0.id) },
            currentFrame: currentFrame,
            sourcePlayheadFrame: sourcePlayheadFrame,
            liveViewStates: liveViewStates.filter { timelineIds.contains($0.key) }
        )
    }

    private func restoreProjectSettings(_ target: ProjectSettingsSnapshot) {
        let timelineIds = Set(target.timelines.map(\.id))
        let current = projectSettingsSnapshot(timelineIds: timelineIds)
        guard current != target else { return }
        for timeline in target.timelines {
            guard let index = timelines.firstIndex(where: { $0.id == timeline.id }) else { continue }
            timelines[index] = timeline
        }
        currentFrame = target.currentFrame
        sourcePlayheadFrame = target.sourcePlayheadFrame
        for id in timelineIds {
            liveViewStates[id] = target.liveViewStates[id]
        }
        registerTimelineUndo("Change Project Settings") { $0.restoreProjectSettings(current) }
        notifyTimelineChanged()
    }

    func checkProjectSettings(for assets: [MediaAsset], adoptFPS: Bool = true) -> ProjectSettingsAction {
        switch SettingsAdoption.forPlacing(assets.map(MediaInfo.init(asset:)), on: timeline, timelines: timelines, adoptFPS: adoptFPS) {
        case .keep:
            return .proceed
        case .configure(let settings):
            applyTimelineSettings(settings)
            return .proceed
        case .mismatch(let settings):
            return .mismatch(clipFPS: settings.fps, clipWidth: settings.width, clipHeight: settings.height)
        }
    }

    func addClipsWithSettingsCheck(assets: [MediaAsset], operation: @escaping @MainActor () -> Void) {
        let action = checkProjectSettings(for: assets)
        switch action {
        case .proceed:
            operation()
        case .mismatch(let clipFPS, let clipWidth, let clipHeight):
            pendingSettingsContinuation = operation
            pendingSettingsMismatch = SettingsMismatch(
                clipFPS: clipFPS,
                clipWidth: clipWidth,
                clipHeight: clipHeight
            )
        }
    }
}
