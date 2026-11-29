import Foundation

// Cached lookup tables for folder path and descendant traversal.
public struct MediaFolderIndex {
    private let byId: [String: MediaFolder]
    private let childrenByParent: [String?: [MediaFolder]]

    public init(_ folders: [MediaFolder]) {
        var byId: [String: MediaFolder] = [:]
        for folder in folders {
            byId[folder.id] = folder
        }

        self.byId = byId
        childrenByParent = Dictionary(grouping: folders, by: \.parentFolderId)
    }

    public func folder(id: String) -> MediaFolder? {
        byId[id]
    }

    public func path(for folderId: String?) -> [MediaFolder] {
        var path: [MediaFolder] = []
        var current = folderId
        var visited: Set<String> = []

        while let id = current, visited.insert(id).inserted, let folder = byId[id] {
            path.append(folder)
            current = folder.parentFolderId
        }

        return Array(path.reversed())
    }

    public func isDescendant(folderId: String, of ancestorId: String) -> Bool {
        var current: String? = folderId
        var visited: Set<String> = []

        while let id = current, visited.insert(id).inserted {
            if id == ancestorId { return true }
            current = byId[id]?.parentFolderId
        }

        return false
    }

    public func idsIncludingDescendants(_ ids: Set<String>) -> Set<String> {
        var all = ids
        for id in ids {
            collectDescendantIds(of: id, into: &all)
        }
        return all
    }

    private func collectDescendantIds(of folderId: String, into ids: inout Set<String>) {
        for child in childrenByParent[folderId] ?? [] where ids.insert(child.id).inserted {
            collectDescendantIds(of: child.id, into: &ids)
        }
    }
}

/// Folders addressed by path, "Hero shots/Takes": segments match case-insensitively.
public enum FolderPaths {
    public static func pathString(_ folderId: String?, folders: [MediaFolder]) -> String? {
        guard let folderId else { return nil }
        let path = MediaFolderIndex(folders).path(for: folderId)
        return path.isEmpty ? nil : path.map(\.name).joined(separator: "/")
    }

    public static func allPaths(_ folders: [MediaFolder]) -> [String] {
        folders
            .compactMap { pathString($0.id, folders: folders) }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Strict resolve; throws with the current folder list when the path doesn't match.
    public static func folderId(atPath path: String, folders: [MediaFolder]) throws -> String {
        guard let id = try resolve(path, folders: folders) else {
            throw ToolError("Folder not found: '\(path)'. Folders: \(listForError(folders))")
        }
        return id
    }

    /// The folder at `path`, or nil when a segment doesn't exist; throws on a malformed or ambiguous path.
    public static func resolve(_ path: String, folders: [MediaFolder]) throws -> String? {
        var parent: String?
        for segment in try segments(path) {
            guard let next = try childFolder(named: segment, under: parent, folders: folders, path: path) else { return nil }
            parent = next
        }
        return parent
    }

    public static func listForError(_ folders: [MediaFolder]) -> String {
        let paths = allPaths(folders)
        return paths.isEmpty ? "(none yet)" : paths.joined(separator: ", ")
    }

    public static func segments(_ path: String) throws -> [String] {
        let segments = path.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }
        guard !segments.isEmpty, segments.allSatisfy({ !$0.isEmpty }) else {
            throw ToolError("Invalid folder path '\(path)'. Use segment names joined by '/', e.g. 'B-roll/Sunset'.")
        }
        return segments
    }

    public static func childFolder(named name: String, under parent: String?, folders: [MediaFolder], path: String) throws -> String? {
        let matches = folders.filter {
            $0.parentFolderId == parent && $0.name.compare(name, options: .caseInsensitive) == .orderedSame
        }
        if matches.count > 1 {
            if let exact = matches.first(where: { $0.name == name }) { return exact.id }
            throw ToolError("Folder path '\(path)' is ambiguous at '\(name)' (\(matches.count) matches). Rename one of the duplicates first.")
        }
        return matches.first?.id
    }

    /// The folder at `path`, creating missing segments with `create(name, parentId)`; returns its id and the paths created.
    public static func resolveOrCreate(
        _ path: String, folders: [MediaFolder], create: (String, String?) -> String
    ) throws -> (id: String, created: [String]) {
        var parent: String?
        var walked: [String] = []
        var created: [String] = []
        for segment in try segments(path) {
            walked.append(segment)
            if created.isEmpty, let existing = try childFolder(named: segment, under: parent, folders: folders, path: path) {
                parent = existing
            } else {
                parent = create(segment, parent)
                created.append(walked.joined(separator: "/"))
            }
        }
        return (parent!, created)
    }
}
