import Foundation
import VideroCore

/// Arguments of the Captions tab's commands.
struct CaptionsRequest: Decodable {
    var timelineId: String?
    var transcriptDirectory: String?
    /// captionSources: the timeline selection. generateCaptions: the selected clips to caption.
    var clipIds: [String]?
    /// generateCaptions: the track to caption; with neither this nor clipIds, the dominant speech track.
    var trackId: String?
    var mediaId: String?
    var style: TextStyle?
    var textChange: TextChange?
    var centerX: Double?
    var centerY: Double?
    var text: String?
    var preset: TextAnimation.Preset?
    var highlight: TextStyle.RGBA?
    var maxWords: Int?
    var maxCharacters: Int?
    var maximumGapSeconds: Double?
}

/// A class so the reply adds one pointer to every EngineResponse, whose debug-build stack frames are already deep.
public final class CaptionsReply: Encodable, Sendable {
    public struct Preset: Encodable, Sendable {
        public var id: String
        public var displayName: String
        public var usesHighlight: Bool
    }

    public struct Setup: Encodable, Sendable {
        public var style: TextStyle
        public var fields: [TextStyleField: TextStyleFieldValue]
        public var center: [Double]
        public var highlight: TextStyle.RGBA
        public var maximumGapSeconds: Double
        public var maximumGapRange: [Double]
        public var perLine: [Preset]
        public var perWord: [Preset]
        /// The gallery cells' sample text, drawn at the cell's size.
        public var sample: Layer
    }

    public struct Track: Encodable, Sendable {
        public var trackId: String
        public var designation: String
        public var clipCount: Int
    }

    /// What can be captioned: the automatic source, the selection's targets, and each track with captionable audio.
    public struct Sources: Encodable, Sendable {
        public var automaticCount: Int
        public var selectedTargetIds: [String]
        public var tracks: [Track]
    }

    /// A text layer as the preview draws it.
    public struct Layer: Encodable, Sendable {
        public var placement: Placement
        public var text: TextLayer
    }

    public let setup: Setup?
    public let style: TextStyle?
    public let fields: [TextStyleField: TextStyleFieldValue]?
    public let sources: Sources?
    public let preview: Layer?

    init(setup: Setup? = nil, style: TextStyle? = nil, sources: Sources? = nil, preview: Layer? = nil) {
        self.setup = setup
        self.style = style
        self.fields = style.map(Self.fields)
        self.sources = sources
        self.preview = preview
    }

    static func fields(_ style: TextStyle) -> [TextStyleField: TextStyleFieldValue] {
        Dictionary(uniqueKeysWithValues: TextStyleField.allCases.map { ($0, $0.value(in: style)) })
    }
}

extension Engine {
    static let captionsCommands: Set<String> = [
        "captionsSetup", "captionStyle", "captionSources", "captionPreview", "generateCaptions", "addSubtitleCaptions",
    ]

    /// The Captions tab's commands, behind one call site to keep the dispatcher's debug stack frame small.
    mutating func captionsCommand(line: String, command: String, requestId: Int) throws -> EngineResponse {
        let r = try JSONDecoder().decode(CaptionsRequest.self, from: Data(line.utf8))
        func need<T>(_ value: T?, _ what: String) throws -> T {
            guard let value else { throw EngineError(code: "invalid_request", message: "\(command) requires \(what)") }
            return value
        }
        var response = EngineResponse(id: requestId, ok: true)
        do {
            switch command {
            case "captionsSetup":
                response.captions = CaptionsReply(setup: Self.captionsSetup())
            case "captionStyle":
                var style = try need(r.style, "style")
                try Self.apply(try need(r.textChange, "textChange"), to: &style)
                response.captions = CaptionsReply(style: style)
            case "captionSources":
                let project = projectState(try timeline(try need(r.timelineId, "timelineId")), frame: 0)
                response.captions = CaptionsReply(sources: Self.captionSources(project, selection: r.clipIds ?? []))
            case "captionPreview":
                let canvas = try timeline(try need(r.timelineId, "timelineId"))
                response.captions = CaptionsReply(preview: try Self.captionPreview(
                    try need(r.text, "text"), style: try need(r.style, "style"), center: try Self.center(r),
                    canvas: canvas, measure: measurer(requestId)
                ))
            case "generateCaptions":
                let timeline = try timeline(try need(r.timelineId, "timelineId"))
                let directory = URL(fileURLWithPath: try need(r.transcriptDirectory, "transcriptDirectory"), isDirectory: true)
                let project = projectState(timeline, frame: 0)
                switch try captionEdit(try Self.captionRequest(r, project: project), project: project, directory: directory, requestId: requestId) {
                case .missing(let jobs):
                    return transcriptsRequired(jobs, requestId: requestId)
                case .edit(var edit):
                    edit.actionName = "Generate Captions"
                    return try commit(edit, project: project, requestId: requestId)
                }
            default:
                let project = projectState(try timeline(try need(r.timelineId, "timelineId")), frame: 0)
                return try commit(try subtitleCaptionEdit(mediaRef: try need(r.mediaId, "mediaId"), project: project, requestId: requestId),
                                  project: project, requestId: requestId)
            }
        } catch let error as ToolError {
            throw EngineError(code: "refused", message: error.message)
        }
        return response
    }

    // MARK: Shared with add_captions

    enum CaptionOutcome {
        case edit(AgentEdit)
        case missing([TranscriptJob])
    }

    /// Captions from cached transcripts, or the files still to transcribe; the agent's add_captions and the tab share it.
    func captionEdit(_ request: CaptionToolRequest, project: AgentProjectState, directory: URL, requestId: Int) throws -> CaptionOutcome {
        guard let scope = request.scope else { throw ToolError("add_captions: subtitle files aren't transcribed.") }
        let session = TranscriptSession(language: nil, scope: scope, project: project)
        switch try cachedTranscripts(for: session, project: project, directory: directory) {
        case .missing(let jobs):
            return .missing(jobs)
        case .found(let set):
            let measure = measurer(requestId)
            let specs = try CaptionSpecBuilder.build(try CaptionTools.specInput(project, request, transcripts: set), measure: measure)
            return .edit(try CaptionTools.captionEdit(project, request, specs: specs, measure: measure))
        }
    }

    /// A subtitle file's cues as one caption group on a new top track, in the default caption style, as the Mac imports them.
    func subtitleCaptionEdit(mediaRef: String, project: AgentProjectState, requestId: Int) throws -> AgentEdit {
        guard let entry = manifest.entries.first(where: { $0.id == mediaRef }) else {
            throw EngineError(code: "media_not_found", message: "Media asset not found: \(mediaRef).")
        }
        guard entry.type == .subtitle else {
            throw EngineError(code: "not_subtitle", message: "\"\(entry.name)\" is \(entry.type.rawValue), not a subtitle file.")
        }
        guard let url = projectURL.flatMap({ entry.expectedURL(projectURL: $0) }), FileManager.default.fileExists(atPath: url.path) else {
            throw EngineError(code: "offline", message: "\"\(entry.name)\" is offline.")
        }
        let cues: [SubtitleCue]
        do {
            cues = try SubtitleFileParser.parse(contentsOf: url)
        } catch {
            throw EngineError(code: "unreadable", message: error.localizedDescription)
        }
        var timeline = project.timeline
        let measure = measurer(requestId)
        let specs = try CaptionSpecBuilder.build(
            cues: cues, fps: timeline.fps, canvasWidth: timeline.width, canvasHeight: timeline.height,
            style: .caption, center: CaptionSpecBuilder.defaultCenter, measure: measure
        )
        guard try !timeline.placeCaptionTrack(specs, measure: measure).isEmpty else {
            throw EngineError(code: "refused", message: SubtitleFileParser.ParseError.noCues.localizedDescription)
        }
        return AgentEdit(actionName: "Add Captions", timeline: timeline)
    }

    // MARK: The tab

    private static func captionsSetup() -> CaptionsReply.Setup {
        let presets = { (list: [TextAnimation.Preset]) in
            list.map { CaptionsReply.Preset(id: $0.rawValue, displayName: $0.displayName, usesHighlight: $0.usesHighlight) }
        }
        let sampleStyle = TextStyle(fontSize: 300)
        let sample = CaptionsReply.Layer(
            placement: Placement(x: 0.04, y: 0.225, width: 0.92, height: 0.55, rotationDegrees: 0,
                                 flipHorizontal: false, flipVertical: false, opacity: 1),
            text: TextLayer(drawing: "Aa Bb Cc", style: sampleStyle.scaledVisualStyle, fillMode: .color)
        )
        let style = TextStyle.caption
        return CaptionsReply.Setup(
            style: style, fields: CaptionsReply.fields(style),
            center: [CaptionSpecBuilder.defaultCenter.x, CaptionSpecBuilder.defaultCenter.y],
            highlight: TextAnimation.defaultHighlight,
            maximumGapSeconds: CaptionGapSettings.default.maximumGapSeconds,
            maximumGapRange: [CaptionGapSettings.maximumGapRange.lowerBound, CaptionGapSettings.maximumGapRange.upperBound],
            perLine: presets([.none] + TextAnimation.Preset.perLine),
            perWord: presets(TextAnimation.Preset.perWord),
            sample: sample
        )
    }

    /// One Style edit to the tab's caption style, with the rules the Text inspector applies to clips.
    private static func apply(_ change: TextChange, to style: inout TextStyle) throws {
        switch change.kind {
        case .field:
            guard let field = change.field, let value = change.value else {
                throw EngineError(code: "invalid_request", message: "field requires field and value")
            }
            do {
                try field.write(value, to: &style)
            } catch {
                let range = field.range.map { " between \($0.lowerBound) and \($0.upperBound)" } ?? ""
                throw EngineError(code: "invalid_value", message: "\(field.rawValue) needs a \(field.kind.rawValue)\(range)")
            }
        case .reset:
            for field in change.fields ?? [] { field.reset(&style, to: .caption) }
        case .content, .fillMode:
            throw EngineError(code: "invalid_request", message: "Captions take a style field or a reset")
        }
    }

    private static func captionSources(_ project: AgentProjectState, selection: [String]) -> CaptionsReply.Sources {
        let timeline = project.timeline
        return CaptionsReply.Sources(
            automaticCount: project.captionTargets(ids: []).count,
            selectedTargetIds: selection.isEmpty ? [] : project.captionTargets(ids: selection).map(\.id),
            tracks: timeline.tracks.indices.compactMap { index in
                let count = project.captionTargets(trackIds: [timeline.tracks[index].id]).count
                guard count > 0 else { return nil }
                return CaptionsReply.Track(trackId: timeline.tracks[index].id, designation: timeline.trackDesignation(at: index), clipCount: count)
            }
        )
    }

    /// The preview caption sized as a generated one, centred on `center` of the canvas.
    private static func captionPreview(
        _ text: String, style: TextStyle, center: (x: Double, y: Double), canvas: Timeline, measure: TextMeasurer
    ) throws -> CaptionsReply.Layer {
        let width = Double(max(1, canvas.width)), height = Double(max(1, canvas.height))
        let size = try TextLayout.naturalSize(
            content: text, style: style, maxWidth: width * CaptionSpecBuilder.maxTextWidthRatio, canvasHeight: height, measure: measure
        )
        let w = size.width / width, h = size.height / height
        return CaptionsReply.Layer(
            placement: Placement(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h, rotationDegrees: 0,
                                 flipHorizontal: false, flipVertical: false, opacity: 1),
            text: TextLayer(drawing: text, style: style.scaledVisualStyle, fillMode: .color)
        )
    }

    private static func center(_ r: CaptionsRequest) throws -> (x: Double, y: Double) {
        guard let x = r.centerX, let y = r.centerY, x.isFinite, y.isFinite else {
            throw EngineError(code: "invalid_request", message: "Captions need a finite centerX and centerY")
        }
        return (x, y)
    }

    /// The tab's settings as the request add_captions makes, refusing limits the Mac's fields can't produce.
    private static func captionRequest(_ r: CaptionsRequest, project: AgentProjectState) throws -> CaptionToolRequest {
        guard let style = r.style else { throw EngineError(code: "invalid_request", message: "generateCaptions requires style") }
        for limit in [r.maxWords, r.maxCharacters] where limit.map({ $0 < 1 }) ?? false {
            throw EngineError(code: "invalid_request", message: "Caption limits are whole numbers of at least 1")
        }
        guard let gap = CaptionGapSettings(maximumGapSeconds: r.maximumGapSeconds ?? CaptionGapSettings.default.maximumGapSeconds) else {
            throw EngineError(code: "invalid_request", message: "maximumGapSeconds must be from 0 through 2")
        }
        let scope: TranscriptionScope
        if let trackId = r.trackId {
            guard project.timeline.tracks.contains(where: { $0.id == trackId }) else {
                throw EngineError(code: "track_not_found", message: "No track \(trackId)")
            }
            scope = .track(id: trackId)
        } else if let clipIds = r.clipIds, !clipIds.isEmpty {
            scope = .clips(ids: project.captionTargets(ids: clipIds).map(\.id))
        } else {
            scope = .automatic
        }
        return CaptionToolRequest(
            scope: scope, style: style, center: try center(r),
            animation: TextAnimation(preset: r.preset ?? .none, highlight: r.highlight ?? TextAnimation.defaultHighlight),
            maxWords: r.maxWords, maxCharacters: r.maxCharacters, gapSettings: gap
        )
    }
}

extension TextLayer {
    /// What text draws as at a frame: `content` in the style's letter case and the fill mode's glyph colours.
    /// `style` is already keyframed and font-scaled.
    init(drawing content: String, style: TextStyle, fillMode: TextFillMode, matteColor: TextStyle.RGBA? = nil) {
        self.init(content: style.displayText(content), style: fillMode.drawnStyle(style), fillMode: fillMode, matteColor: matteColor)
    }
}
