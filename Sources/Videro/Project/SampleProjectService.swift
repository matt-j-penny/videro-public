import AppKit
import Foundation

@MainActor
@Observable
final class SampleProjectService {
    static let shared = SampleProjectService()

    typealias Summary = SampleProjectSummary

    private var baseURL: URL? { BackendConfig.convexHttpURL }

    // MARK: - Listing

    func fetchSamples() async throws -> [Summary] {
        guard let base = baseURL else { throw SampleProjectError.notConfigured }
        let (data, response) = try await URLSession.shared.data(from: base.appendingPathComponent("v1/samples"))
        try Self.throwIfHTTPError(response)
        return try SampleProjectSummary.decodeList(data)
    }

    // MARK: - Materialization

    /// Builds a new `.videro` package for `slug` and returns its URL. Reports
    /// download progress (0...1) on the main actor. Cleans up a partial package
    /// if anything fails.
    func materialize(slug: String, onProgress: @escaping (Double) -> Void) async throws -> URL {
        guard let base = baseURL else { throw SampleProjectError.notConfigured }
        let (data, response) = try await URLSession.shared.data(from: SampleProjectPackage.resolveURL(base: base, slug: slug))
        try Self.throwIfHTTPError(response)
        let package = try SampleProjectPackage.parse(data)

        let fm = FileManager.default
        let slugDir = Self.cacheSlugDir(slug: slug)
        try? fm.removeItem(at: slugDir)   // clear any stale/partial copy before re-downloading
        let dest = slugDir.appendingPathComponent(package.packageName)
        let mediaDir = dest.appendingPathComponent(Project.mediaDirectoryName, isDirectory: true)

        do {
            try fm.createDirectory(at: mediaDir, withIntermediateDirectories: true)
            try package.projectData.write(to: dest.appendingPathComponent(ProjectPackage.timelineFilename))
            try package.manifestData.write(to: dest.appendingPathComponent(ProjectPackage.manifestFilename))

            if let posterURL = package.posterURL {
                try? await Self.downloadFile(from: posterURL, to: dest.appendingPathComponent(Project.thumbnailFilename))
            }

            // Download every package file (media + chat transcript) concurrently.
            let total = max(1, package.downloads.count)
            var completed = 0
            onProgress(0)
            try await withThrowingTaskGroup(of: Void.self) { group in
                for download in package.downloads {
                    group.addTask {
                        try await Self.downloadFile(
                            from: download.url, to: dest.appendingPathComponent(download.relativePath)
                        )
                    }
                }
                for try await _ in group {
                    completed += 1
                    onProgress(Double(completed) / Double(total))
                }
            }
        } catch {
            try? fm.removeItem(at: slugDir)
            Log.project.error("materialize sample failed slug=\(slug) error=\(error.localizedDescription)")
            throw error
        }

        Log.project.notice("materialized sample slug=\(slug) at \(dest.lastPathComponent)")
        return dest
    }

    // MARK: - Helpers

    nonisolated private static func throwIfHTTPError(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else { throw SampleProjectError.http(http.statusCode) }
    }

    /// Download `url` to `target`, creating parent dirs and replacing any existing file.
    nonisolated private static func downloadFile(from url: URL, to target: URL) async throws {
        let (tmp, response) = try await URLSession.shared.download(from: url)
        try throwIfHTTPError(response)
        let fm = FileManager.default
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: target)
        try fm.moveItem(at: tmp, to: target)
    }

    func cachedURL(slug: String) -> URL? {
        let dir = Self.cacheSlugDir(slug: slug)
        let contents = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        return contents?.first { $0.pathExtension == ProjectPackage.fileExtension }
    }

    private static func cacheSlugDir(slug: String) -> URL {
        cacheRoot().appendingPathComponent(SampleProjectPackage.safeName(slug), isDirectory: true)
    }

    private static func cacheRoot() -> URL {
        let base = (try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )) ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Videro/Samples", isDirectory: true)
    }
}
