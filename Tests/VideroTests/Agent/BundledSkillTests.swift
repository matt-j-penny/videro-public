import Foundation
import Testing
@testable import Videro

@MainActor
@Suite("Bundled skills")
struct BundledSkillTests {
    @Test(arguments: ["rough-cut", "screen-recording-edit", "storyboard"])
    func bundledSkillShipsWithinLimits(id: String) async throws {
        let entry = try #require(await SkillCatalog.loadBundledEntries().first { $0.id == id })
        let url = try #require(entry.bundledURL)
        #expect(SkillCatalog.bodyURL(for: entry) == url)
        #expect(entry.description.count <= Skill.Limits.maximumDescriptionLength)
        let text = try await Self.read(url)
        let body = try #require(SkillFrontmatter.requiredFields(text)?.body)
        #expect(body.count <= Skill.Limits.maximumInstructionsLength)
    }

    @Test func bundledEntryReplacesCommunityEntryWithSameID() {
        let bundled = entry(id: "rough-cut", sha: "bundled", bundledURL: URL(fileURLWithPath: "/b/SKILL.md"))
        let merged = SkillCatalog.merged(
            bundled: [bundled],
            remote: [entry(id: "rough-cut", sha: "remote"), entry(id: "color-grading", sha: "remote")]
        )
        #expect(merged.map(\.id) == ["rough-cut", "color-grading"])
        #expect(merged.first?.sha == "bundled")
    }

    @Test func installsBundledSkillIntoSkillsFolder() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("videro-bundled-skills-\(UUID().uuidString)", isDirectory: true)
        let store = SkillStore(directory: directory)
        await store.reloadSkills()
        let entry = try #require(await SkillCatalog.loadBundledEntries().first { $0.id == "rough-cut" })

        let installed = await store.install(entry)

        #expect(installed)
        #expect(store.skills.contains { $0.id == "rough-cut" && $0.name == entry.name })
        #expect(store.installed["rough-cut"] == entry.sha)
        #expect(store.origin(for: "rough-cut") == .community)
        await removeDirectory(directory)
    }

    private func entry(id: String, sha: String, bundledURL: URL? = nil) -> SkillCatalogEntry {
        SkillCatalogEntry(
            id: id, name: id, description: id, sha: sha, path: "\(id)/SKILL.md", bundledURL: bundledURL
        )
    }

    @concurrent
    private static func read(_ url: URL) async throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    @concurrent
    private func removeDirectory(_ directory: URL) async {
        try? FileManager.default.removeItem(at: directory)
    }
}
