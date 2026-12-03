import Foundation

/// Writes a self-contained `.videro` package: every resolvable media reference is copied
/// into the new bundle's `media/` directory and rewritten to a project-relative source
public enum VideroProjectExporter {

    public struct Report: Codable, Equatable, Sendable {
        /// Entry ids that were `.external` and are now bundled.
        public var collected: [String] = []
        /// Already-internal media files copied across.
        public var copiedInternal: Int = 0
        /// Entries whose source file couldn't be found, so they couldn't be included.
        public var missing: [Missing] = []
        /// Total bytes copied into the new bundle.
        public var totalBytes: Int64 = 0

        public init() {}

        public struct Missing: Codable, Equatable, Sendable {
            public var id: String
            public var name: String

            public init(id: String, name: String) {
                self.id = id
                self.name = name
            }
        }

        public var warnings: [String] {
            guard !missing.isEmpty else { return [] }
            let files = missing.count == 1 ? "media file was" : "media files were"
            return ["\(missing.count) \(files) missing and could not be included."]
        }
    }

    /// The staging folder is created beside `destURL`; `onStaging` names it before anything is written,
    /// so a host that kills the export can remove it.
    @discardableResult
    public static func export(
        projectFile: ProjectFile,
        manifest: MediaManifest,
        sourceProjectURL: URL?,
        to destURL: URL,
        progress: (@Sendable (Double) -> Void)? = nil,
        onStaging: (URL) -> Void = { _ in }
    ) throws -> Report {
        let fm = FileManager.default
        let parent = destURL.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appendingPathComponent(".videro-export-\(UUID().uuidString).partial", isDirectory: true)
        let mediaDir = staging.appendingPathComponent(ProjectPackage.mediaDirectoryName, isDirectory: true)
        onStaging(staging)
        try fm.createDirectory(at: mediaDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        var report = Report()
        var newEntries: [MediaManifestEntry] = []
        var relativePathBySource: [String: String] = [:]   // dedup: absolute source path -> media/<file>
        let total = max(1, manifest.entries.count)

        for (index, entry) in manifest.entries.enumerated() {
            try Task.checkCancellation()
            defer { progress?(Double(index + 1) / Double(total)) }

            guard let srcURL = entry.expectedURL(projectURL: sourceProjectURL),
                  fm.fileExists(atPath: srcURL.path) else {
                report.missing.append(.init(id: entry.id, name: entry.name))
                newEntries.append(entry)                    // keep the (dangling) reference as-is
                continue
            }

            let key = srcURL.standardizedFileURL.path
            let relativePath: String
            if let existing = relativePathBySource[key] {
                relativePath = existing
            } else {
                let dest = uniqueURL(in: mediaDir, preferredName: filename(for: entry, sourceURL: srcURL), fm: fm)
                try copyFile(from: srcURL, to: dest, fm: fm)
                relativePath = "\(ProjectPackage.mediaDirectoryName)/\(dest.lastPathComponent)"
                relativePathBySource[key] = relativePath
                report.totalBytes += fileSize(dest, fm: fm)
                if case .project = entry.source { report.copiedInternal += 1 }
            }

            if case .external = entry.source { report.collected.append(entry.id) }
            var rewritten = entry
            rewritten.source = .project(relativePath: relativePath)
            newEntries.append(rewritten)
        }

        var newManifest = manifest
        newManifest.entries = newEntries

        let encoder = JSONEncoder()
        try Task.checkCancellation()
        try encoder.encode(projectFile).write(to: staging.appendingPathComponent(ProjectPackage.timelineFilename))
        try encoder.encode(newManifest).write(to: staging.appendingPathComponent(ProjectPackage.manifestFilename))

        // Carry across non-media bundle contents (thumbnail, chat history) when present.
        if let sourceProjectURL {
            try Task.checkCancellation()
            copyIfPresent(ProjectEntry.thumbnailFilename, from: sourceProjectURL, to: staging, fm: fm)
            copyIfPresent(ChatSessionStore.dirName, from: sourceProjectURL, to: staging, fm: fm)
        }

        try Task.checkCancellation()
        if fm.fileExists(atPath: destURL.path) {
            _ = try fm.replaceItemAt(destURL, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: destURL)
        }
        return report
    }

    /// What packaging would collect, for the export sheet; reads file sizes, so call it off the main thread.
    public struct Summary: Codable, Equatable, Sendable {
        public var collect = 0
        public var missing = 0
        public var bytes: Int64 = 0

        public init() {}
    }

    public static func summary(entries: [MediaManifestEntry], projectURL: URL?) -> Summary {
        let fm = FileManager.default
        var summary = Summary()
        for entry in entries {
            guard let url = entry.expectedURL(projectURL: projectURL), fm.fileExists(atPath: url.path) else {
                summary.missing += 1
                continue
            }
            if case .external = entry.source { summary.collect += 1 }
            summary.bytes += fileSize(url, fm: fm)
        }
        return summary
    }

    // MARK: - Helpers

    private static func filename(for entry: MediaManifestEntry, sourceURL: URL) -> String {
        switch entry.source {
        case .project:
            return sourceURL.lastPathComponent                 // preserve existing internal name
        case .external:
            let ext = sourceURL.pathExtension
            let base = "import-\(entry.id.prefix(8))"
            return ext.isEmpty ? base : "\(base).\(ext)"
        }
    }

    /// Appends `-1`, `-2`, … to avoid clobbering an already-written file of the same name.
    private static func uniqueURL(in dir: URL, preferredName: String, fm: FileManager) -> URL {
        let candidate = dir.appendingPathComponent(preferredName)
        guard fm.fileExists(atPath: candidate.path) else { return candidate }
        let ns = preferredName as NSString
        let base = ns.deletingPathExtension
        let ext = ns.pathExtension
        var n = 1
        while true {
            let name = ext.isEmpty ? "\(base)-\(n)" : "\(base)-\(n).\(ext)"
            let url = dir.appendingPathComponent(name)
            if !fm.fileExists(atPath: url.path) { return url }
            n += 1
        }
    }

    private static func copyIfPresent(_ name: String, from source: URL, to staging: URL, fm: FileManager) {
        let src = source.appendingPathComponent(name)
        guard fm.fileExists(atPath: src.path) else { return }
        try? fm.copyItem(at: src, to: staging.appendingPathComponent(name))
    }

    private static func copyFile(from source: URL, to destination: URL, fm: FileManager) throws {
        _ = fm.createFile(atPath: destination.path, contents: nil)
        do {
            let reader = try FileHandle(forReadingFrom: source)
            let writer = try FileHandle(forWritingTo: destination)
            defer {
                try? reader.close()
                try? writer.close()
            }
            while let data = try reader.read(upToCount: 4 * 1024 * 1024), !data.isEmpty {
                try Task.checkCancellation()
                try writer.write(contentsOf: data)
            }
        } catch {
            try? fm.removeItem(at: destination)
            throw error
        }
    }

    private static func fileSize(_ url: URL, fm: FileManager) -> Int64 {
        ((try? fm.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
    }
}
