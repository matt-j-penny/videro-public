import Foundation

/// A named directory under ~/Library/Caches/Videro with size/clear helpers.
struct DiskCache: Sendable {
    static let rootDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Videro", isDirectory: true)

    let directory: URL

    init(named name: String) {
        self.init(directory: Self.rootDirectory.appendingPathComponent(name, isDirectory: true))
    }

    init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func size() -> Int64 { Self.bytes(at: directory) }

    /// Total size of all files under a directory, recursively.
    static func bytes(at directory: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: [.fileSizeKey]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    /// Cache key fragment that busts when the underlying file is replaced.
    static func sizeMtimeTag(for url: URL) -> String {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? Int) ?? 0
        let modified = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(size)_\(Int(modified))"
    }

    @concurrent
    static func loadSizeMtimeTag(for url: URL) async -> String {
        sizeMtimeTag(for: url)
    }

    /// Deletes files unused for `maxAge`, then the least recently used until `caches` together fit in `maxBytes`.
    /// Returns the bytes freed.
    @discardableResult
    static func trim(_ caches: [DiskCache], maxBytes: Int64, maxAge: TimeInterval, now: Date = .now) -> Int64 {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentAccessDateKey, .contentModificationDateKey, .isRegularFileKey]
        var files: [(url: URL, size: Int64, lastUsed: Date)] = []
        for cache in caches {
            guard let enumerator = FileManager.default.enumerator(at: cache.directory, includingPropertiesForKeys: Array(keys)) else { continue }
            for case let url as URL in enumerator {
                guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
                let lastUsed = max(values.contentAccessDate ?? .distantPast, values.contentModificationDate ?? .distantPast)
                files.append((url, Int64(values.fileSize ?? 0), lastUsed))
            }
        }
        files.sort { $0.lastUsed > $1.lastUsed }
        var kept: Int64 = 0
        var freed: Int64 = 0
        var isFull = false
        for file in files {
            isFull = isFull || now.timeIntervalSince(file.lastUsed) > maxAge || kept + file.size > maxBytes
            guard isFull else {
                kept += file.size
                continue
            }
            do {
                try FileManager.default.removeItem(at: file.url)
                freed += file.size
            } catch {
                kept += file.size
            }
        }
        return freed
    }

    func clear() {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for entry in entries {
            try? fm.removeItem(at: entry)
        }
    }
}
