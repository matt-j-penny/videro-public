import Foundation
import Testing
@testable import Videro

@Suite("Disk cache trimming")
struct DiskCacheTrimTests {
    private let now = Date(timeIntervalSince1970: 2_000_000_000)

    @Test func keepsTheMostRecentlyUsedFilesWithinTheBudgetAcrossCaches() throws {
        let (first, second) = (try makeCache(), try makeCache())
        defer { [first, second].forEach { try? FileManager.default.removeItem(at: $0.directory) } }
        let newest = try write(first, "newest", bytes: 40, usedDaysAgo: 0)
        let middle = try write(second, "middle", bytes: 40, usedDaysAgo: 1)
        let oldestSmall = try write(first, "oldest", bytes: 10, usedDaysAgo: 2)

        let freed = DiskCache.trim([first, second], maxBytes: 100, maxAge: 30 * 86_400, now: now)

        #expect(freed == 0)
        #expect([newest, middle, oldestSmall].allSatisfy { FileManager.default.fileExists(atPath: $0.path) })

        DiskCache.trim([first, second], maxBytes: 85, maxAge: 30 * 86_400, now: now)

        #expect(FileManager.default.fileExists(atPath: newest.path))
        #expect(FileManager.default.fileExists(atPath: middle.path))
        #expect(!FileManager.default.fileExists(atPath: oldestSmall.path))
    }

    @Test func deletesFilesUnusedForLongerThanTheMaximumAge() throws {
        let cache = try makeCache()
        defer { try? FileManager.default.removeItem(at: cache.directory) }
        let recent = try write(cache, "recent", bytes: 10, usedDaysAgo: 13)
        let stale = try write(cache, "stale", bytes: 10, usedDaysAgo: 15)

        let freed = DiskCache.trim([cache], maxBytes: .max, maxAge: 14 * 86_400, now: now)

        #expect(freed == 10)
        #expect(FileManager.default.fileExists(atPath: recent.path))
        #expect(!FileManager.default.fileExists(atPath: stale.path))
    }

    private func makeCache() throws -> DiskCache {
        DiskCache(directory: FileManager.default.temporaryDirectory.appending(path: "disk-cache-trim-\(UUID().uuidString)"))
    }

    private func write(_ cache: DiskCache, _ name: String, bytes: Int, usedDaysAgo days: Double) throws -> URL {
        var url = cache.directory.appending(path: name)
        try Data(count: bytes).write(to: url)
        var values = URLResourceValues()
        let used = now.addingTimeInterval(-days * 86_400)
        values.contentAccessDate = used
        values.contentModificationDate = used
        try url.setResourceValues(values)
        return url
    }
}
