import Foundation

/// What timeline interchange documents read about media: manifest entries and the files found on disk.
public struct ExportMediaLibrary: Sendable {
    private let entries: [String: MediaManifestEntry]
    private let availableURLs: [String: URL]

    /// `availableURL` returns the entry's file only when it exists; call it off the main thread.
    public init(manifest: MediaManifest, availableURL: (MediaManifestEntry) -> URL?) {
        var entries: [String: MediaManifestEntry] = [:]
        var urls: [String: URL] = [:]
        for entry in manifest.entries where entries[entry.id] == nil {
            entries[entry.id] = entry
            urls[entry.id] = availableURL(entry)
        }
        self.entries = entries
        self.availableURLs = urls
    }

    /// The manifest's files that exist under `projectURL`.
    public init(manifest: MediaManifest, projectURL: URL?) {
        self.init(manifest: manifest) { entry in
            entry.expectedURL(projectURL: projectURL).flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        }
    }

    public func entry(for mediaRef: String) -> MediaManifestEntry? {
        entries[mediaRef]
    }

    public func resolveURL(for mediaRef: String) -> URL? {
        availableURLs[mediaRef]
    }

    public func displayName(for mediaRef: String) -> String {
        entries[mediaRef]?.name ?? "Offline"
    }
}
