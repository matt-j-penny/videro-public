import Foundation
import VideroCore

/// One request line. `command` selects the operation; the other fields are its arguments.
public struct EngineRequest: Decodable, Sendable {
    public var id: Int
    public var command: String
    public var path: String?
    public var timelineId: String?
    public var frame: Int?
    public var clipIds: [String]?
    public var clipId: String?
    public var leadClipId: String?
    public var edge: String?
    public var deltaFrames: Int?
    public var trackDelta: Int?
    /// Trim and move: move linked partners too (Alt/Option turns this off).
    public var linked: Bool?
    /// Trim and move: return the result without applying or recording it.
    public var preview: Bool?
    /// setClipProperty: put the property back to its default instead of setting `value`.
    public var reset: Bool?
    /// toggleKeyframe: the animatable property, as VideroCore names it.
    public var keyframeProperty: String?
    /// text: the Text inspector edit.
    public var textChange: TextChange?
    /// Trim and move: snap the dragged edges to clip edges, markers and the playhead.
    public var snap: SnapRequest?
    public var fps: Int?
    /// applyTimelineSettings: a canvas size, a quality preset label, or an aspect ratio such as "3:2".
    public var width: Int?
    public var height: Int?
    public var quality: String?
    public var aspectRatio: String?
    public var frames: [Int]?
    public var clips: [ClipFrames]?
    public var mediaIds: [String]?
    /// addToTimeline: the source seconds [start, end] to place of some media, keyed by media id; the rest is placed whole.
    public var segments: [String: [Double]]?
    public var trackIndex: Int?
    /// addToTimeline: insert at `frame` and push later clips along instead of overwriting.
    public var ripple: Bool?
    public var property: ClipProperty?
    /// setClipProperty: opacity (0...1), volume in dB, rotation and tilt in degrees, scale as width in canvas widths,
    /// text size in points, or a fade in seconds.
    public var value: Double?
    /// setClipProperty position: top-left in canvas fractions; a missing axis keeps its value.
    public var x: Double?
    public var y: Double?
    /// callTool: the agent tool to run, its JSON arguments, and where transcripts are cached.
    public var tool: String?
    public var arguments: String?
    public var transcriptDirectory: String?
    /// callTool and chat: folders of SKILL.md playbooks, the user's first so theirs win.
    public var skillDirectories: [String]?
    /// Mention commands: the draft's mentions so far, which new ones are named apart from.
    public var mentions: [AgentMention]?
    /// appendChat and deleteChat: the chat, and the messages to add.
    public var chatId: String?
    public var messages: [AgentMessage]?
    /// updateMarker: the marker's new values, keyed by its id.
    public var marker: TimelineMarker?
    public var markerId: String?
    public var markerIds: [String]?
    /// updateMarker: the part the Index tab changed, which names the undo step: color, status, comment, time or duration.
    public var markerChange: String?
    /// moveMarker: `frame` is the marker's new end rather than its new start (Alt-drag).
    public var movingEnd: Bool?
    /// setRipplesMarkers: whether ripple edits move markers after the edit point.
    public var ripplesMarkers: Bool?
    /// parseTimecodes: what the user typed.
    public var texts: [String]?
    /// applyVoiceNote: the transcript to add to `marker`, and the colour dictated markers take.
    public var voiceNote: String?
    public var colorHex: String?
    /// adjust: the Adjust inspector edit. adjust, text and setClipProperty: a live drag step rather than the committed edit.
    public var change: LookChange?
    public var live: Bool?
    /// clipLooks: the effect ids of each Adjust section to report on.
    public var sections: [[String]]?
    /// frame: render a queued export's snapshot instead of a live timeline.
    public var snapshotId: String?
    /// prepareExport and exportSummary: the export sheet's choices, as VideroCore names them.
    public var exportSettings: ExportSettingsRequest?
}

public enum ClipProperty: String, Decodable, Sendable {
    case opacity, volume, position, rotation, scale, textSize, tiltX, tiltY, fadeIn, fadeOut
}

/// A file to import with what probing found; numbers the probe could not read stay nil.
public struct ImportItem: Decodable, Sendable {
    public var path: String
    public var durationSeconds: Double?
    public var hasAudio: Bool?
    public var width: Int?
    public var height: Int?
    public var fps: Double?
}

public struct ClipFrames: Decodable, Sendable {
    public var clipId: String
    public var frames: [Int]
}

/// One response line. `error` is a stable machine-readable code; `message` says why it failed, or on success what the editor tells the user.
public struct EngineResponse: Encodable, Sendable {
    public var id: Int?
    public var ok: Bool
    public var error: String?
    public var message: String?
    /// For edits: whether the timeline changed. False means nothing was recorded for undo.
    public var changed: Bool?
    public var project: ProjectSummary?
    public var editState: EditState?
    /// split: right-half clip ids. undo/redo: the timeline restored and its action.
    public var clipIds: [String]?
    public var timelineId: String?
    public var actionName: String?
    /// Trim and move previews: the timeline as it would be.
    public var previewTimeline: TimelineSummary?
    public var audioPlan: AudioPlan?
    /// Trim and move: the delta actually used after snapping, and where it snapped.
    public var deltaFrames: Int?
    public var snap: SnapReply?
    /// importMedia: files that could not be imported, with why.
    public var skippedPaths: [SkippedPath]?
    public var frame: FrameLayers?
    public var timecodes: [String]?
    public var sourceTimes: [[Double?]]?
    public var clipProperties: [ClipPropertyValues]?
    /// clipProperties: the accepted range of each value, as [min, max].
    public var propertyRanges: [String: [Double]]?
    /// listTools: the MCP tools/list entries, as JSON.
    public var toolsJSON: String?
    /// listTools: what the MCP server tells clients when they connect.
    public var instructions: String?
    /// Mention commands: the new mentions, or for mentionHint those the text still references.
    public var mentions: [AgentMention]?
    /// mentionHint: the context block sent ahead of the message.
    public var hint: String?
    /// agentModels: the models the agent panel offers.
    public var agentModels: [AgentModelInfo]?
    /// listChats: the project's saved chats, newest first.
    public var chats: [ChatSummary]?
    /// callTool: what the tool returned for the agent.
    public var toolResult: AgentToolReply?
    /// callTool failed with transcripts_required, or timelineTranscript lacks these: transcribe them, then ask again.
    public var transcriptsNeeded: [TranscriptJob]?
    /// addMarker: the marker created.
    public var markerId: String?
    /// applyVoiceNote: the marker with the note added, not yet applied to the timeline.
    public var marker: TimelineMarker?
    /// parseTimecodes: frames, nil where the text is not a timecode.
    public var frames: [Int?]?
    /// markerRequests: the open markers with comments and the agent prompt asking for them.
    public var markerRequests: MarkerRequests?
    /// markerRequestProgress: share of the run's markers no longer open.
    public var progress: Double?
    /// Adjust inspector commands.
    public var adjust: AdjustReply?
    /// Text inspector commands.
    public var text: TextReply?
    /// applyTimelineSettings: the canvas made, or that a preview would make.
    public var canvas: CanvasSettings?
    /// copyClips and cutClips: the copied clips as clipboard JSON, which paste takes back.
    public var clipboard: String?
    /// slip previews: the source frames the clip would start and end on, for the two-up preview.
    public var slipPreview: SlipPreview?
    /// prepareExport: the job for the app's export queue.
    public var preparedExport: PreparedExport?
    /// exportOptions: what the export sheet offers.
    public var exportOptions: ExportOptions?
    /// exportSummary: the export sheet's footer for the current choices.
    public var exportSummary: ExportSummary?
    /// Media library commands: what was made or found.
    public var library: MediaLibraryReply?
    /// timelineTranscript: the Index tab's transcripts.
    public var transcriptIndex: TranscriptIndexReply?
    /// Captions tab commands.
    public var captions: CaptionsReply?
    /// silenceDetection: the Audio tab's Silence Detection.
    public var silence: SilenceReply?

    static func failure(_ id: Int?, _ error: EngineError) -> EngineResponse {
        EngineResponse(id: id, ok: false, error: error.code, message: error.message)
    }
}

public struct EngineError: Error, Sendable {
    public var code: String
    public var message: String
}

public struct ProjectSummary: Encodable, Sendable {
    public var path: String
    public var activeTimelineId: String
    /// Timelines with a tab open, in tab order.
    public var openTimelineIds: [String] = []
    public var timelines: [TimelineSummary]
    /// In library order, which is the order media was added.
    public var media: [MediaSummary]
    public var folders: [MediaFolder]
    public var editState: EditState
}

public struct MediaSummary: Encodable, Sendable {
    public var id: String
    public var name: String
    public var type: String
    public var durationSeconds: Double
    /// The file when it exists on disk.
    public var path: String?
    public var sourceAspect: Double?
    public var hasAudio: Bool
    public var folderId: String?
}

public struct EditState: Encodable, Sendable, Equatable {
    /// True when there are changes not yet saved.
    public var edited: Bool
    public var undoActionName: String?
    public var redoActionName: String?
}

public struct TimelineSummary: Encodable, Sendable {
    public var id: String
    public var name: String
    public var fps: Int
    public var width: Int
    public var height: Int
    public var durationFrames: Int
    public var durationTimecode: String
    public var outputColorSpace: String
    public var outputColorSpaceName: String
    public var tracks: [TrackSummary]
    /// In display order.
    public var markers: [TimelineMarker]
    public var folderId: String?
}

public struct MarkerRequests: Encodable, Sendable {
    public var markerIds: [String]
    public var prompt: String
}

public struct TrackSummary: Encodable, Sendable {
    public var id: String
    public var type: String
    public var designation: String
    public var name: String?
    public var hidden: Bool
    public var muted: Bool
    public var syncLocked: Bool
    public var height: Double
    public var clips: [ClipSummary]
}

public struct ClipSummary: Encodable, Sendable {
    public var id: String
    public var name: String
    public var mediaType: String
    public var sourceClipType: String
    public var startFrame: Int
    public var durationFrames: Int
    public var durationLabel: String
    /// Resolved media file when it exists on disk.
    public var mediaPath: String?
    /// Source width / height from the media manifest, when known.
    public var sourceAspect: Double?
    /// Clip gain in dB, for waveform display.
    public var volumeDb: Double
    /// Clips that select, split and delete together with this one.
    public var linkedClipIds: [String]
    /// The media id, or the nested timeline's id for a sequence clip.
    public var mediaRef: String = ""
    public var speed: Double = 1
}

/// The first and last source frames a slipped clip would show.
public struct SlipPreview: Encodable, Sendable {
    public var clipId: String
    public var path: String?
    public var inSeconds: Double?
    public var outSeconds: Double?
    public var deltaFrames: Int
}

/// Visual layers at one timeline frame, top first.
public struct FrameLayers: Encodable, Sendable {
    public var timelineId: String
    public var frame: Int
    public var timecode: String
    public var layers: [FrameLayer]
}

public struct FrameLayer: Encodable, Sendable {
    public enum Status: String, Encodable, Sendable {
        case ready
        case offline
        case unsupported
    }

    public var clipId: String
    public var mediaType: String
    public var status: Status
    public var path: String?
    public var sourceSeconds: Double?
    public var placement: Placement
    /// Text layers: what to draw and how, at this frame.
    public var text: TextLayer?
    /// Crop, effects, masks, edges and blend mode resolved at this frame.
    public var look: LayerLook?
    /// The media's pixel size, which spatial effect params are measured in.
    public var sourceWidth: Int?
    public var sourceHeight: Int?
}

public struct TextLayer: Encodable, Sendable {
    /// Content with the style's letter case applied.
    public var content: String
    /// Keyframed style at this frame, with its font scale applied, as the glyphs draw: white for footage and inverted fills.
    public var style: TextStyle
    public var fillMode: TextFillMode
    /// Footage fill: the color covering the canvas outside the glyphs.
    public var matteColor: TextStyle.RGBA?
}

/// Where a layer sits on the canvas, in fractions of canvas width and height from the top-left.
public struct Placement: Encodable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var rotationDegrees: Double
    public var flipHorizontal: Bool
    public var flipVertical: Bool
    public var opacity: Double
    /// Tilted text: where the canvas-sized text raster's top-left, top-right, bottom-right and bottom-left corners land,
    /// as x, y canvas fractions; it already includes the rotation.
    public var tiltCorners: [Double]?
}

/// What the timeline mix plays: one segment per audible clip, with gain per timeline frame from VideroCore.
public struct AudioPlan: Encodable, Sendable {
    public var timelineId: String
    public var fps: Int
    public var segments: [AudioSegment]
    public var skipped: [SkippedAudio]
}

public struct AudioSegment: Encodable, Sendable {
    public var clipId: String
    public var path: String
    public var startFrame: Int
    public var durationFrames: Int
    public var sourceStartSeconds: Double
    /// Constant gain, or nil when `gains` varies per frame.
    public var gain: Float?
    public var gains: [Float]?
}

public struct SkippedAudio: Encodable, Sendable {
    public enum Reason: String, Encodable, Sendable { case offline, speed, nested }
    public var clipId: String
    public var reason: Reason
}

public struct SnapRequest: Decodable, Sendable {
    public var pixelsPerFrame: Double
    public var playheadFrame: Int
    /// Sticky state from the previous reply in the same drag.
    public var snappedTo: Int?
    public var probeOffset: Int?
}

public struct SnapReply: Encodable, Sendable, Equatable {
    /// The frame snapped to, or nil when nothing is in range.
    public var frame: Int?
    public var snappedTo: Int?
    public var probeOffset: Int
}

public struct SkippedPath: Encodable, Sendable {
    public var path: String
    public var reason: String
}

/// Inspector values of one clip at a frame; nil where the property doesn't apply to the clip.
public struct ClipPropertyValues: Encodable, Sendable {
    public var clipId: String
    public var opacity: Double?
    public var volumeDb: Double?
    public var x: Double?
    public var y: Double?
    public var rotation: Double?
    /// Width in canvas widths; nil for text, which sizes by font.
    public var scale: Double?
    /// Text: size in points at the frame, and the static X and Y tilt in degrees.
    public var textSize: Double?
    public var tiltX: Double?
    public var tiltY: Double?
    /// Clips with audio: fade lengths in seconds.
    public var fadeIn: Double?
    public var fadeOut: Double?
    /// Properties with keyframes, where an edit sets a keyframe at the frame.
    public var animated: [String]
    /// Timeline frames of each animated property's keyframes, in order.
    public var keyframes: [String: [Int]]
    public var startFrame: Int
    public var endFrame: Int
}

public struct AgentToolReply: Encodable, Sendable {
    public var text: String
    public var isError: Bool
    /// Images the tool returns with its text, such as inspect_color's frames.
    public var images: [AgentImage]?
}

public struct AgentImage: Encodable, Sendable {
    public var base64: String
    public var mediaType: String
}

/// A media file to transcribe and the cache file the transcript belongs in.
public struct TranscriptJob: Encodable, Sendable, Equatable {
    public var mediaRef: String
    public var path: String
    public var outPath: String
}
