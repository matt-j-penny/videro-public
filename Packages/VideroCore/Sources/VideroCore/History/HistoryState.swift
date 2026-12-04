import Foundation

/// The parts of a project its edit history tracks: everything an edit can change, without view state.
public struct HistoryState: Codable, Sendable, Equatable {
    public var timelines: [Timeline]
    public var multicamGroups: [MulticamSource]
    public var storyboard: Storyboard?
    public var media: MediaManifest

    public init(timelines: [Timeline], multicamGroups: [MulticamSource], storyboard: Storyboard?, media: MediaManifest) {
        self.timelines = timelines
        self.multicamGroups = multicamGroups
        self.storyboard = storyboard
        self.media = media
    }

    /// Sorted-key JSON, so the same state always encodes, and hashes, the same.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }
}
