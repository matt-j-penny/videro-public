import Foundation

/// A project settings change, ready to commit as one undoable action.
public struct ProjectSettingsEdit: Sendable {
    public let actionName: String
    public let settings: TimelineSettings
    public let reply: String
}

/// set_project_settings: frame rate, resolution and aspect ratio.
public enum ProjectSettingsTools {
    fileprivate struct SetProjectSettingsInput: DecodableToolArgs {
        let fps: Int?
        let width: Int?
        let height: Int?
        let aspectRatio: String?
        let quality: String?
        static let allowedKeys: Set<String> = ["fps", "width", "height", "aspectRatio", "quality"]
    }

    /// Validated settings arguments, resolved against a timeline when applied.
    public struct Request: Sendable {
        fileprivate let input: SetProjectSettingsInput
        public let aspectRatio: CanvasAspectRatio?
        public let quality: QualityPreset?

        public func resolve(for timeline: Timeline) throws -> TimelineSettings {
            var size = (input.width ?? timeline.width, input.height ?? timeline.height)
            if let aspectRatio {
                do {
                    size = try aspectRatio.resolution(shortEdge: quality?.shortEdge ?? min(timeline.width, timeline.height))
                } catch {
                    throw ToolError(error.localizedDescription)
                }
            } else if let quality, size.0 > 0, size.1 > 0 {
                size = quality.resolution(currentWidth: size.0, currentHeight: size.1)
            }
            let changesResolution = input.width != nil || aspectRatio != nil || quality != nil
            guard size.0 > 0, size.1 > 0,
                  !changesResolution || (size.0 <= 8_192 && size.1 <= 8_192) else {
                throw ToolError("Resolution must be positive and no larger than 8192 pixels on either edge")
            }
            return TimelineSettings(fps: input.fps ?? timeline.fps, width: size.0, height: size.1)
        }
    }

    public static func request(_ args: [String: Any]) throws -> Request {
        let input: SetProjectSettingsInput = try decodeToolArgs(args, path: "set_project_settings")
        guard input.fps != nil || input.width != nil || input.height != nil
                || input.aspectRatio != nil || input.quality != nil else {
            throw ToolError("Provide at least one of: fps, width, height, aspectRatio, quality")
        }
        guard (input.width == nil) == (input.height == nil) else {
            throw ToolError("Provide both width and height")
        }
        if input.width != nil, input.aspectRatio != nil || input.quality != nil {
            throw ToolError("Explicit dimensions can't be combined with aspectRatio or quality")
        }
        if let fps = input.fps, !(1...120).contains(fps) {
            throw ToolError("fps must be between 1 and 120 (got \(fps))")
        }
        let aspectRatio: CanvasAspectRatio? = try input.aspectRatio.map {
            do { return try CanvasAspectRatio($0) }
            catch { throw ToolError(error.localizedDescription) }
        }
        let quality: QualityPreset? = try input.quality.map {
            switch $0 {
            case "720p": return .hd720
            case "1080p": return .fullHD
            case "2K": return .twoK
            case "4K": return .fourK
            default:
                throw ToolError("Unknown quality '\($0)'. Use one of: 720p, 1080p, 2K, 4K")
            }
        }
        return Request(input: input, aspectRatio: aspectRatio, quality: quality)
    }

    public static func setProjectSettings(_ project: AgentProjectState, _ args: [String: Any]) throws -> ProjectSettingsEdit {
        let settings = try request(args).resolve(for: project.timeline)
        let previous = TimelineSettings(project.timeline)
        var changed: [String] = []
        if settings.fps != previous.fps { changed.append("fps") }
        if settings.width != previous.width || settings.height != previous.height { changed.append("resolution") }

        var payload: [String: Any] = [
            "fps": settings.fps,
            "resolution": "\(settings.width)x\(settings.height)",
            "aspectRatio": CanvasAspectRatio.displayLabel(width: settings.width, height: settings.height),
            "changed": changed,
        ]
        if changed.isEmpty {
            payload["note"] = "Settings already matched."
        } else if changed.contains("fps") {
            payload["note"] = "Clip frames rescaled to \(settings.fps)fps — re-read get_timeline before frame-based edits."
        }
        return ProjectSettingsEdit(actionName: "Set Project Settings (Agent)", settings: settings, reply: agentJSONString(payload) ?? "{}")
    }
}
