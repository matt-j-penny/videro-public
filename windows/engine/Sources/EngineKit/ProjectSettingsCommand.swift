import Foundation
import VideroCore

/// A timeline's canvas as the inspector shows it.
public struct CanvasSettings: Encodable, Sendable {
    public var fps: Int
    public var width: Int
    public var height: Int
    public var aspectRatioLabel: String
}

extension Engine {
    /// The inspector's project settings menus: a frame rate for every timeline, and a canvas size, quality preset or
    /// aspect ratio for `timelineId`, as one undo step. `preview` only reports the canvas it would make.
    mutating func applyTimelineSettings(_ request: EngineRequest) throws -> EngineResponse {
        guard let timelineId = request.timelineId else {
            throw EngineError(code: "invalid_request", message: "applyTimelineSettings requires timelineId")
        }
        guard let timeline = file?.timelines.first(where: { $0.id == timelineId }) else {
            throw EngineError(code: "timeline_not_found", message: "No timeline \(timelineId)")
        }
        var settings = TimelineSettings(timeline)
        if let fps = request.fps { settings.fps = fps }
        if let width = request.width, let height = request.height {
            (settings.width, settings.height) = (width, height)
        }
        if let label = request.quality {
            guard let preset = QualityPreset.allCases.first(where: { $0.label == label }) else {
                throw EngineError(code: "invalid_request", message: "Unknown quality \(label)")
            }
            (settings.width, settings.height) = preset.resolution(currentWidth: timeline.width, currentHeight: timeline.height)
        }
        if let ratio = request.aspectRatio {
            do {
                (settings.width, settings.height) = try CanvasAspectRatio(ratio).resolution(shortEdge: min(timeline.width, timeline.height))
            } catch let error as AspectRatioError {
                throw EngineError(code: "invalid_aspect_ratio", message: error.localizedDescription)
            }
        }
        guard (1...1_000).contains(settings.fps), (2...8_192).contains(settings.width), (2...8_192).contains(settings.height) else {
            throw EngineError(code: "invalid_request", message: "applyTimelineSettings needs fps 1...1000 and a canvas 2...8192 pixels per edge")
        }
        let canvas = CanvasSettings(fps: settings.fps, width: settings.width, height: settings.height,
                                    aspectRatioLabel: CanvasAspectRatio.displayLabel(width: settings.width, height: settings.height))
        if request.preview == true {
            var response = EngineResponse(id: request.id, ok: true, changed: false, editState: editState)
            response.canvas = canvas
            return response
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
        var response = try editProject(timelineId: timelineId, actionName: "Change Project Settings", requestId: request.id) {
            $0.applySettings(settings, activeTimelineId: timelineId, sourceDimensions: state.sourceDimensions(of:))
        }
        response.canvas = canvas
        return response
    }
}
