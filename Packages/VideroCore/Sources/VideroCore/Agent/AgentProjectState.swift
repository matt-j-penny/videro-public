import Foundation

/// The open project as agent tools read it.
public struct AgentProjectState {
    public var timeline: Timeline
    public var timelines: [Timeline]
    public var currentFrame: Int
    public var multicamGroups: [MulticamSource]
    public var media: [AgentMedia]
    /// The media library as saved: entries and folders.
    public var manifest: MediaManifest
    /// Whether ripple edits carry timeline markers along.
    public var ripplesMarkers: Bool

    public init(timeline: Timeline, timelines: [Timeline], currentFrame: Int, multicamGroups: [MulticamSource], media: [AgentMedia], manifest: MediaManifest, ripplesMarkers: Bool) {
        self.timeline = timeline
        self.timelines = timelines
        self.currentFrame = currentFrame
        self.multicamGroups = multicamGroups
        self.media = media
        self.manifest = manifest
        self.ripplesMarkers = ripplesMarkers
    }
}

/// A media library item as the agent tools see it.
public struct AgentMedia: Sendable {
    public var id: String
    public var type: ClipType
    public var hasAudio: Bool

    public init(id: String, type: ClipType, hasAudio: Bool) {
        self.id = id
        self.type = type
        self.hasAudio = hasAudio
    }
}

/// A tool's change, ready to commit as one undoable action: the edited timeline and what to report.
public struct AgentEdit {
    public var actionName: String
    public var timeline: Timeline
    public var touched: [String]
    public var extra: [String: Any]
    public var notes: [String]

    public init(actionName: String, timeline: Timeline, touched: [String] = [], extra: [String: Any] = [:], notes: [String] = []) {
        self.actionName = actionName
        self.timeline = timeline
        self.touched = touched
        self.extra = extra
        self.notes = notes
    }
}
