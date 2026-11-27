import Foundation

/// One entry in the published catalog.json. `sha` is a content hash of the SKILL.md
/// and is the version anchor: a changed sha means an update is available.
struct SkillCatalogEntry: Codable, Identifiable, Sendable {
    let id: String
    let name: String
    let description: String
    let sha: String
    let path: String
    /// Set for skills that ship inside the app, resolved off the main actor at load.
    var bundledURL: URL? = nil

    private enum CodingKeys: String, CodingKey { case id, name, description, sha, path }
}

/// Skills bundled with the app plus the community catalog fetched from GitHub.
@Observable
@MainActor
final class SkillCatalog {
    static let shared = SkillCatalog()

    /// Catalog source. Override with the VIDERO_SKILLS_BASE env var to test against a
    /// local clone, e.g. file:///path/to/videro-skills.
    static var base: String {
        ProcessInfo.processInfo.environment["VIDERO_SKILLS_BASE"]
            ?? "https://raw.githubusercontent.com/palmier-io/palmier-skills/main"
    }

    private(set) var entries: [SkillCatalogEntry] = []
    private var bundledEntries: [SkillCatalogEntry] = []
    private var remoteEntries: [SkillCatalogEntry] = []
    private(set) var isLoading = false
    private(set) var lastError: String?

    private static var cacheURL: URL {
        DiskCache.rootDirectory.appendingPathComponent("skills-catalog.json")
    }

    private init() { loadCache() }

    func entry(id: String) -> SkillCatalogEntry? { entries.first { $0.id == id } }

    static func bodyURL(for entry: SkillCatalogEntry) -> URL? {
        entry.bundledURL ?? URL(string: "\(base)/\(entry.path)")
    }

    /// A bundled skill wins over a community entry with the same id.
    nonisolated static func merged(
        bundled: [SkillCatalogEntry],
        remote: [SkillCatalogEntry]
    ) -> [SkillCatalogEntry] {
        let bundledIDs = Set(bundled.map(\.id))
        return bundled + remote.filter { !bundledIDs.contains($0.id) }
    }

    @concurrent
    static func loadBundledEntries() async -> [SkillCatalogEntry] {
        guard let root = BundledResource.url("Skills"),
              let directories = try? FileManager.default.contentsOfDirectory(
                  at: root, includingPropertiesForKeys: nil
              )
        else {
            Log.agent.error("bundled skills folder missing")
            return []
        }
        return directories.compactMap { directory -> SkillCatalogEntry? in
            let id = directory.lastPathComponent
            let skillURL = directory.appendingPathComponent("SKILL.md")
            guard let data = try? Data(contentsOf: skillURL),
                  let text = String(data: data, encoding: .utf8),
                  let fields = SkillFrontmatter.requiredFields(text)
            else {
                Log.agent.error("bundled skill \(id) is unreadable or missing frontmatter")
                return nil
            }
            return SkillCatalogEntry(
                id: id,
                name: fields.name,
                description: fields.description,
                sha: SkillStore.sha12(data),
                path: "Skills/\(id)/SKILL.md",
                bundledURL: skillURL
            )
        }
        .sorted { $0.id < $1.id }
    }

    private func loadCache() {
        guard let data = try? Data(contentsOf: Self.cacheURL),
              let decoded = try? JSONDecoder().decode([SkillCatalogEntry].self, from: data)
        else { return }
        remoteEntries = decoded
        entries = Self.merged(bundled: bundledEntries, remote: remoteEntries)
    }

    @discardableResult
    func refresh() async -> Bool {
        guard !isLoading, let url = URL(string: "\(Self.base)/catalog.json") else { return false }
        isLoading = true
        defer {
            entries = Self.merged(bundled: bundledEntries, remote: remoteEntries)
            isLoading = false
        }
        bundledEntries = await Self.loadBundledEntries()
        do {
            let data = try await Self.fetch(url)
            remoteEntries = try JSONDecoder().decode([SkillCatalogEntry].self, from: data)
            lastError = nil
            try? FileManager.default.createDirectory(
                at: Self.cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try? data.write(to: Self.cacheURL)
            Log.agent.notice("skill catalog loaded \(self.remoteEntries.count) entries from \(Self.base)")
            return true
        } catch {
            lastError = error.localizedDescription
            Log.agent.error("skill catalog refresh failed (\(Self.base)): \(error.localizedDescription)")
            return false
        }
    }

    /// Reads a catalog/body URL. File URLs are read directly
    @concurrent
    static func fetch(_ url: URL) async throws -> Data {
        if url.isFileURL { return try Data(contentsOf: url) }
        let (data, response) = try await URLSession.shared.data(from: url)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw URLError(.badServerResponse)
        }
        return data
    }
}
