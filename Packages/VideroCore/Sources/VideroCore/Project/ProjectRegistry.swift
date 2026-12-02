import Foundation

/// A project the home screen lists: where it is, when it was added, and when it was last opened.
public struct ProjectEntry: Codable, Identifiable, Sendable, Equatable {
    public static let registryFilename = "project-registry.json"
    /// The cover image a project package keeps for the home screen.
    public static let thumbnailFilename = "thumbnail.jpg"

    public let id: UUID
    public var url: URL
    public var createdDate: Date
    public var lastOpenedDate: Date

    public init(id: UUID = UUID(), url: URL, createdDate: Date, lastOpenedDate: Date) {
        self.id = id
        self.url = url
        self.createdDate = createdDate
        self.lastOpenedDate = lastOpenedDate
    }

    public var name: String { url.deletingPathExtension().lastPathComponent }
}

/// The project registry's rules: one entry per project file, listed by when it was last opened.
extension Array where Element == ProjectEntry {
    public static func decodeRegistry(_ data: Data) -> [ProjectEntry] {
        (try? JSONDecoder().decode([ProjectEntry].self, from: data)) ?? []
    }

    public func encodedRegistry() throws -> Data {
        try JSONEncoder().encode(self)
    }

    public var sortedByLastOpened: [ProjectEntry] {
        sorted { $0.lastOpenedDate > $1.lastOpenedDate }
    }

    /// Projects whose name contains `query`, ignoring case and accents; all of them for an empty query.
    public func matching(_ query: String) -> [ProjectEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return sortedByLastOpened }
        return sortedByLastOpened.filter {
            $0.name.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    public func id(for url: URL) -> UUID? {
        let resolved = url.standardizedFileURL
        return first { $0.url.standardizedFileURL == resolved }?.id
    }

    /// Adds the project, or marks an already listed one as just opened.
    public mutating func register(_ url: URL, now: Date = Date()) {
        let resolved = url.standardizedFileURL
        if let index = firstIndex(where: { $0.url.standardizedFileURL == resolved }) {
            self[index].lastOpenedDate = now
        } else {
            append(ProjectEntry(url: resolved, createdDate: now, lastOpenedDate: now))
        }
    }

    public mutating func remove(_ url: URL) {
        let resolved = url.standardizedFileURL
        removeAll { $0.url.standardizedFileURL == resolved }
    }

    /// Follows a project that moved, as after Save As.
    public mutating func updateURL(from oldURL: URL, to newURL: URL, now: Date = Date()) {
        let resolvedOld = oldURL.standardizedFileURL
        guard let index = firstIndex(where: { $0.url.standardizedFileURL == resolvedOld }) else { return }
        self[index].url = newURL.standardizedFileURL
        self[index].lastOpenedDate = now
    }
}
