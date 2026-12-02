import Foundation
import VideroCore

extension Engine {
    /// The inspector's project settings menus: frame rate for every timeline, canvas size for `timelineId`, as one undo step.
    mutating func applyTimelineSettings(timelineId: String, fps: Int, width: Int, height: Int, requestId: Int) throws -> EngineResponse {
        guard (1...1_000).contains(fps), (2...8_192).contains(width), (2...8_192).contains(height) else {
            throw EngineError(code: "invalid_request", message: "applyTimelineSettings needs fps 1...1000 and a canvas 2...8192 pixels per edge")
        }
        guard let timeline = file?.timelines.first(where: { $0.id == timelineId }) else {
            throw EngineError(code: "timeline_not_found", message: "No timeline \(timelineId)")
        }
        let state = AgentProjectState(
            timeline: timeline,
            timelines: file?.timelines ?? [timeline],
            currentFrame: 0,
            multicamGroups: file?.multicamGroups ?? [],
            media: manifest.entries.map(MediaInfo.init(entry:)),
            manifest: manifest,
            ripplesMarkers: ripplesMarkers
        )
        return try editProject(timelineId: timelineId, actionName: "Change Project Settings", requestId: requestId) {
            $0.applySettings(TimelineSettings(fps: fps, width: width, height: height), activeTimelineId: timelineId,
                             sourceDimensions: state.sourceDimensions(of:))
        }
    }
}
