import Foundation
import Testing
@testable import Videro

@Suite("Mastermind skills")
@MainActor
struct MastermindSkillTests {
    @Test(arguments: [("mastermind", true), ("someone-else", false), (nil, false)])
    func detectsSkillsMarkedWithTheMastermindCommunity(community: String?, expected: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let skill = directory.appendingPathComponent("ugc-editing")
        try FileManager.default.createDirectory(at: skill, withIntermediateDirectories: true)
        let field = community.map { "community: \($0)\n" } ?? ""
        try Data("---\nname: UGC editing\ndescription: Edit UGC.\n\(field)---\n\nSteps".utf8)
            .write(to: skill.appendingPathComponent("SKILL.md"))

        let store = SkillStore(directory: directory)
        await store.reloadSkills()

        #expect(store.hasScanned)
        #expect(store.hasMastermindSkills == expected)
    }
}
