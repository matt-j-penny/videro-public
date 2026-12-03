import Foundation

/// Media panel rules shared by every editor: folder moves, deletion and what it takes with it.
public enum MediaLibraryNaming {
    public static let newFolderName = "New Folder"
}

extension MediaFolderIndex {
    /// The folders that can move under `parent`: not already there, not the target, and not one of its ancestors.
    public func movableFolderIds(_ ids: Set<String>, to parent: String?) -> Set<String> {
        ids.filter { id in
            guard let folder = folder(id: id), folder.parentFolderId != parent, id != parent else { return false }
            if let parent, isDescendant(folderId: parent, of: id) { return false }
            return true
        }
    }
}

/// What deleting media panel items removes. Folders take their subfolders and media; every timeline but the last may go.
public struct MediaLibraryDeletion: Equatable, Sendable {
    /// Selected folders that exist.
    public let folderIds: Set<String>
    /// Selected media outside the deleted folders.
    public let mediaIds: Set<String>
    /// Selected timelines in project order, leaving at least one.
    public let timelineIds: [String]
    /// True when every timeline was selected and the last one is kept.
    public let keepsLastTimeline: Bool

    public init(folderIds: Set<String>, mediaIds: Set<String>, timelineIds: Set<String>, manifest: MediaManifest, timelines: [Timeline]) {
        let index = MediaFolderIndex(manifest.folders)
        let folders = folderIds.filter { index.folder(id: $0) != nil }
        let removedFolders = index.idsIncludingDescendants(folders)
        let entries = Dictionary(manifest.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.folderIds = folders
        self.mediaIds = mediaIds.filter { id in
            guard let entry = entries[id] else { return false }
            return entry.folderId.map { !removedFolders.contains($0) } ?? true
        }
        let selected = timelines.filter { timelineIds.contains($0.id) }.map(\.id)
        self.timelineIds = Array(selected.prefix(max(0, timelines.count - 1)))
        keepsLastTimeline = selected.count > self.timelineIds.count
    }

    public var itemCount: Int { folderIds.count + mediaIds.count + timelineIds.count }

    public var actionName: String {
        guard itemCount == 1 else { return "Delete Media Items" }
        if !folderIds.isEmpty { return "Delete Folder" }
        if !timelineIds.isEmpty { return "Delete Timeline" }
        return "Delete Media"
    }

    public static let lastTimelineRefusal = "Can't delete every timeline — the project needs at least one."
}

extension MediaManifest {
    /// Removes folders with their subfolders and the media inside them; returns the ids removed.
    @discardableResult
    public mutating func removeFolders(_ ids: Set<String>) -> (folderIds: Set<String>, mediaIds: Set<String>) {
        let folderIds = MediaFolderIndex(folders).idsIncludingDescendants(ids)
        let mediaIds = Set(entries.filter { $0.folderId.map(folderIds.contains) ?? false }.map(\.id))
        entries.removeAll { mediaIds.contains($0.id) }
        folders.removeAll { folderIds.contains($0.id) }
        return (folderIds, mediaIds)
    }
}

extension Array where Element == Timeline {
    /// Removes every clip using `mediaIds`; a timeline that loses clips also drops its empty tracks. Returns the clip ids removed.
    @discardableResult
    public mutating func removeClips(referencingMedia mediaIds: Set<String>) -> Set<String> {
        var removed: Set<String> = []
        for i in indices {
            var touched = false
            for t in self[i].tracks.indices {
                let hits = self[i].tracks[t].clips.filter { mediaIds.contains($0.mediaRef) }
                guard !hits.isEmpty else { continue }
                removed.formUnion(hits.map(\.id))
                self[i].tracks[t].clips.removeAll { mediaIds.contains($0.mediaRef) }
                touched = true
            }
            if touched { self[i].tracks.removeAll(where: \.clips.isEmpty) }
        }
        return removed
    }

    /// Timelines are never deleted with their folder; those inside `folderIds` move to the top level.
    public mutating func moveToTopLevel(fromFolders folderIds: Set<String>) {
        for i in indices where self[i].folderId.map(folderIds.contains) == true {
            self[i].folderId = nil
        }
    }
}
