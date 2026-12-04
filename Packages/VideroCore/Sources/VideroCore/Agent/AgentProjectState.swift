import Foundation

/// The open project as agent tools read it.
public struct AgentProjectState: Sendable {
    public var timeline: Timeline
    public var timelines: [Timeline]
    public var currentFrame: Int
    public var multicamGroups: [MulticamSource]
    public var media: [MediaInfo]
    /// The media library as saved: entries and folders.
    public var manifest: MediaManifest
    /// Whether ripple edits carry timeline markers along.
    public var ripplesMarkers: Bool
    /// Clips the user has selected in the timeline.
    public var selectedClipIds: Set<String>
    /// The user's selected [start, end) frame range, if any.
    public var selectedRange: Range<Int>?
    /// Each media asset's file path on disk, by asset id.
    public var mediaPaths: [String: String]
    /// Assets whose files are missing.
    public var offlineMediaIds: Set<String>

    public init(timeline: Timeline, timelines: [Timeline], currentFrame: Int, multicamGroups: [MulticamSource], media: [MediaInfo], manifest: MediaManifest, ripplesMarkers: Bool, selectedClipIds: Set<String> = [], selectedRange: Range<Int>? = nil, mediaPaths: [String: String] = [:], offlineMediaIds: Set<String> = []) {
        self.timeline = timeline
        self.timelines = timelines
        self.currentFrame = currentFrame
        self.multicamGroups = multicamGroups
        self.media = media
        self.manifest = manifest
        self.ripplesMarkers = ripplesMarkers
        self.selectedClipIds = selectedClipIds
        self.selectedRange = selectedRange
        self.mediaPaths = mediaPaths
        self.offlineMediaIds = offlineMediaIds
    }

    public func timeline(for id: String) -> Timeline? {
        timelines.first { $0.id == id }
    }

    public func mediaInfo(for id: String) -> MediaInfo? {
        media.first { $0.id == id }
    }

    public func sourceDimensions(of clip: Clip) -> (width: Int, height: Int)? {
        clip.sourceDimensions(media: mediaInfo(for: clip.mediaRef), resolveTimeline: timeline(for:))
    }
}

/// A tool's change, ready to commit as one undoable action: the edited timeline and what to report.
public struct AgentEdit {
    public var actionName: String
    /// Project settings the host applies to every timeline before installing `timeline`.
    public var settings: TimelineSettings?
    public var timeline: Timeline
    public var touched: [String]
    public var extra: [String: Any]
    public var notes: [String]

    public init(actionName: String, settings: TimelineSettings? = nil, timeline: Timeline, touched: [String] = [], extra: [String: Any] = [:], notes: [String] = []) {
        self.actionName = actionName
        self.settings = settings
        self.timeline = timeline
        self.touched = touched
        self.extra = extra
        self.notes = notes
    }
}
