import Foundation
import Testing
@testable import Vidiot

@Suite("Editing profiles")
@MainActor
struct EditingProfileTests {
    private static let manifest = #"""
    {
      "meta": {"name": "Example Creator", "version": 1},
      "base": {
        "pacing": {"cutsPerMin": 14, "breaths": "cut", "letItBreathe": ["after a joke", "before a reveal"]},
        "captions": {"enabled": false, "maxWords": 3},
        "zzzCustom": {"note": "kept"}
      },
      "profiles": {"shorts": {"label": "Shorts", "pacing": {"cutsPerMin": 28}}},
      "templates": [{"id": "lower-third"}]
    }
    """#

    private func makeStore() throws -> (store: EditingProfileStore, directory: URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("profiles-\(UUID().uuidString)")
        let defaults = try #require(UserDefaults(suiteName: "profiles-test-\(UUID().uuidString)"))
        return (EditingProfileStore(directory: directory, defaults: defaults), directory)
    }

    @Test func importsAVideoManifest() throws {
        let profile = try EditingProfile(manifest: Data(Self.manifest.utf8))
        #expect(profile.name == "Example Creator")
        #expect(profile.sections["pacing"]?[[.key("cutsPerMin")]] == .number(14))
        #expect(profile.sections["captions"]?[[.key("enabled")]] == .bool(false))
        #expect(profile.variants["shorts"]?[[.key("pacing"), .key("cutsPerMin")]] == .number(28))
        // Manifest order first, then anything this version doesn't know about.
        #expect(profile.orderedSectionKeys == ["pacing", "captions", "zzzCustom"])
    }

    @Test func refusesAFileThatIsNotAManifest() {
        #expect(throws: (any Error).self) { try EditingProfile(manifest: Data(#"{"name": "x"}"#.utf8)) }
        #expect(throws: (any Error).self) { try EditingProfile(manifest: Data("not json".utf8)) }
    }

    @Test func starterProfileHasTheMainSections() {
        let profile = EditingProfile.starter(name: "Mine")
        for section in ["identity", "pacing", "audio", "music", "captions", "motionGraphics", "color", "workflow"] {
            #expect(profile.sections[section] != nil, "missing \(section)")
        }
    }

    @Test func labelsReadAsWords() {
        #expect(EditingProfile.label(for: "cutsPerMin") == "Cuts per min")
        #expect(EditingProfile.label(for: "broll") == "B-roll")
        #expect(EditingProfile.label(for: "motionGraphics") == "Motion graphics")
        #expect(EditingProfile.label(for: "underVoiceDb") == "Under voice db")
    }

    @Test func editsOneValueAndLeavesTheRest() throws {
        var value = try #require(try EditingProfile(manifest: Data(Self.manifest.utf8)).sections["pacing"])
        value.set(.number(20), at: [.key("cutsPerMin")])
        value.set(.string("pause"), at: [.key("letItBreathe"), .index(1)])
        value.set(.bool(true), at: [.key("doesNotExist")])
        #expect(value[[.key("cutsPerMin")]] == .number(20))
        #expect(value[[.key("letItBreathe"), .index(1)]] == .string("pause"))
        #expect(value[[.key("breaths")]] == .string("cut"))
        #expect(value[[.key("doesNotExist")]] == nil)
    }

    @Test func wholeNumbersStayWholeInTheFile() throws {
        let data = try JSONEncoder().encode(JSONValue.object(["a": .number(14), "b": .number(1.5)]))
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(text.contains("\"a\":14"))
        #expect(text.contains("\"b\":1.5"))
    }

    @Test func storeSavesProfilesAndSurvivesARestart() throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try store.add(try EditingProfile(manifest: Data(Self.manifest.utf8)))
        #expect(store.activeProfileID == first.id)
        let second = try store.add(.starter(name: "Example Creator"))
        #expect(second.name == "Example Creator 2")
        try store.update(first.id) { $0.sections["pacing"]?.set(.number(9), at: [.key("cutsPerMin")]) }

        let defaults = try #require(UserDefaults(suiteName: "profiles-test-\(UUID().uuidString)"))
        let reopened = EditingProfileStore(directory: directory, defaults: defaults)
        #expect(reopened.profiles.map(\.name) == ["Example Creator", "Example Creator 2"])
        #expect(reopened.profile(matching: "example creator")?.sections["pacing"]?[[.key("cutsPerMin")]] == .number(9))
        #expect(reopened.profile(matching: second.id)?.name == "Example Creator 2")
    }

    @Test func deletingTheActiveProfileActivatesAnother() throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try store.add(.starter(name: "A"))
        let second = try store.add(.starter(name: "B"))
        #expect(store.activeProfileID == first.id)
        try store.delete(first.id)
        #expect(store.activeProfileID == second.id)
        try store.delete(second.id)
        #expect(store.activeProfile == nil)
    }

    @Test func agentCanListAndReadProfilesWithNoProjectOpen() throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let harness = ToolHarness(timeline: Fixtures.timeline())

        let empty = harness.executor.editingProfiles([:], store: store)
        #expect(ToolHarness.textOf(empty).contains("No editing profiles yet"))

        let profile = try store.add(try EditingProfile(manifest: Data(Self.manifest.utf8)))
        let listed = ToolHarness.textOf(harness.executor.editingProfiles(["action": "list"], store: store))
        #expect(listed.contains("Example Creator"))
        #expect(listed.contains("\"active\":true"))
        #expect(listed.contains("shorts"))

        let byName = harness.executor.editingProfiles(["profile": "example creator"], store: store)
        #expect(byName.isError == false)
        #expect(ToolHarness.textOf(byName).contains("\"cutsPerMin\":14"))
        #expect(ToolHarness.textOf(byName).contains("\"cutsPerMin\":28"))

        let active = harness.executor.editingProfiles(["action": "get"], store: store)
        #expect(ToolHarness.textOf(active).contains(profile.id))

        let missing = harness.executor.editingProfiles(["profile": "nope"], store: store)
        #expect(missing.isError == true)
        #expect(ToolHarness.textOf(missing).contains("Example Creator"))
    }

    @Test func toolIsOfferedThroughMCPAndInTheSideChat() {
        #expect(ToolDefinitions.mcpServer.contains { $0.name == .editingProfiles })
        #expect(ToolDefinitions.inAppAgent.contains { $0.name == .editingProfiles })
    }
}
