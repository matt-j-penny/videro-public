import Foundation
import Testing
@testable import Videro

@Suite("Editing profiles")
@MainActor
struct EditingProfileTests {
    private func makeStore() throws -> (store: EditingProfileStore, directory: URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("profiles-\(UUID().uuidString)")
        let defaults = try #require(UserDefaults(suiteName: "profiles-test-\(UUID().uuidString)"))
        return (EditingProfileStore(directory: directory, defaults: defaults), directory)
    }

    @Test func storeSavesProfilesAndSurvivesARestart() throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try store.add(EditingProfile(name: "Example Creator"))
        #expect(store.activeProfileID == first.id)
        let second = try store.add(EditingProfile(name: "Example Creator"))
        #expect(second.name == "Example Creator 2")
        try store.update(first.id) { $0.rules = ["No zooms"] }

        let defaults = try #require(UserDefaults(suiteName: "profiles-test-\(UUID().uuidString)"))
        let reopened = EditingProfileStore(directory: directory, defaults: defaults)
        #expect(reopened.profiles.map(\.name) == ["Example Creator", "Example Creator 2"])
        #expect(reopened.profile(matching: "example creator")?.rules == ["No zooms"])
        #expect(reopened.profile(matching: second.id)?.name == "Example Creator 2")
    }

    @Test func deletingTheActiveProfileActivatesAnother() throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try store.add(EditingProfile(name: "A"))
        let second = try store.add(EditingProfile(name: "B"))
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

        let profile = try store.add(EditingProfile(name: "Example Creator"))
        try store.update(profile.id) { $0.rules = ["Digits not words"] }
        let listed = ToolHarness.textOf(harness.executor.editingProfiles(["action": "list"], store: store))
        #expect(listed.contains("Example Creator"))
        #expect(listed.contains("\"active\":true"))

        let byName = harness.executor.editingProfiles(["profile": "example creator"], store: store)
        #expect(byName.isError == false)
        #expect(ToolHarness.textOf(byName).contains("Digits not words"))
        #expect(!ToolHarness.textOf(byName).contains("sections"))

        let active = harness.executor.editingProfiles(["action": "get"], store: store)
        #expect(ToolHarness.textOf(active).contains(profile.id))

        let missing = harness.executor.editingProfiles(["profile": "nope"], store: store)
        #expect(missing.isError == true)
        #expect(ToolHarness.textOf(missing).contains("Example Creator"))
    }

    @Test func profileWithOldManifestSectionsLoadsAndDropsThem() throws {
        let data = Data(#"{"id": "p1", "name": "Old", "sections": {"pacing": {"cutsPerMin": 9}}, "variants": {}}"#.utf8)
        let profile = try JSONDecoder().decode(EditingProfile.self, from: data)
        #expect(profile.rules.isEmpty && profile.templates.isEmpty)
        #expect(!String(decoding: try JSONEncoder().encode(profile), as: UTF8.self).contains("sections"))
        #expect(profile.brand == EditingProfile.Brand())
        #expect(profile.cutting == EditingProfile.Cutting())
        #expect(profile.captions.isEmpty && profile.motionGraphics.isEmpty)
    }

    @Test func styleNotesSurviveSavingAndReachTheAgent() throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let profile = try store.add(EditingProfile(name: "Example Creator"))
        try store.update(profile.id) {
            $0.captions = "Numbers as digits"
            $0.motionGraphics = "Keep graphics off the face"
            $0.musicAndAudio = "Duck music under the voice"
            $0.brollAndLayouts = "Speaker bottom right"
        }

        let defaults = try #require(UserDefaults(suiteName: "profiles-test-\(UUID().uuidString)"))
        let reopened = try #require(EditingProfileStore(directory: directory, defaults: defaults).profile(matching: profile.id))
        #expect(reopened.captions == "Numbers as digits")
        #expect(reopened.brollAndLayouts == "Speaker bottom right")

        let text = ToolHarness.textOf(ToolHarness(timeline: Fixtures.timeline()).executor.editingProfiles(["action": "get"], store: store))
        for note in ["Numbers as digits", "Keep graphics off the face", "Duck music under the voice", "Speaker bottom right"] {
            #expect(text.contains(note))
        }
    }

    @Test func cutValuesOutOfRangeFallBackToDefaults() throws {
        let data = Data(#"{"handleBeforeFrames": 40, "handleAfterFrames": 5, "minimumPauseSeconds": 0}"#.utf8)
        let cutting = try JSONDecoder().decode(EditingProfile.Cutting.self, from: data)
        #expect(cutting.handles == CutHandles(before: CutHandles.default.before, after: 5))
        #expect(cutting.minimumPauseSeconds == SilenceRemovalSettings.default.minimumPauseSeconds)
    }

    @Test func brandFillsOnlyWhatTheCallLeavesUnset() {
        let brand = EditingProfile.Brand(accentColor: "#FF0000", textColor: "#FFFFFF", headingFont: "Inter")
        let filled = brand.filling(["animation": "highlight", "style": ["color": "#000000"]], font: brand.headingFont)
        let style = filled["style"] as? [String: Any]
        #expect(style?["fontName"] as? String == "Inter")
        #expect(style?["color"] as? String == "#000000")
        #expect(filled["highlightColor"] as? String == "#FF0000")
        #expect((brand.filling(["fillMode": "footage"], font: nil)["style"] as? [String: Any])?["color"] == nil)
    }

    @Test func profileLinksTemplatesByIdAndTheAgentSeesTheirPages() throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let profile = try store.add(EditingProfile(name: "Mine"))
        let kept = MotionTemplate(id: "lower-third", name: "Lower Third", path: "lower-third.html", description: "", technical: .init(width: 1920, height: 1080))
        let gone = MotionTemplate(id: "user-gone", name: "Old Card", path: "user-gone/index.html", description: "", technical: .init(width: 1920, height: 1080))
        try store.addTemplate(kept, to: profile.id)
        try store.addTemplate(kept, to: profile.id)
        try store.addTemplate(gone, to: profile.id)
        #expect(store.profile(matching: profile.id)?.templates.map(\.templateID) == ["lower-third", "user-gone"])

        let root = URL(fileURLWithPath: "/Library/Templates")
        let library = MotionTemplateLibrary(builtInRoot: root, userRoot: directory, builtIn: [kept], user: [])
        let text = ToolHarness.textOf(ToolHarness(timeline: Fixtures.timeline()).executor.editingProfiles(["profile": "Mine"], store: store, templates: library))
        #expect(text.contains(#"\/Library\/Templates\/lower-third.html"#))
        #expect(text.contains("\"missing\":true"))

        try store.removeTemplate("user-gone", from: profile.id)
        #expect(store.profile(matching: profile.id)?.templates.map(\.templateID) == ["lower-third"])
    }

    @Test func soundEffectsAreCopiedIntoTheStoreAndTheAgentSeesTheirPaths() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source/Whoosh.WAV")
        try await Task.detached {
            try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("RIFF".utf8).write(to: source)
        }.value
        let profile = try store.add(EditingProfile(name: "Mine"))
        try await store.importSoundEffects(from: [source], to: profile.id)
        let effect = try #require(store.profile(matching: profile.id)?.soundEffects.first)
        #expect(effect.name == "Whoosh")
        #expect(effect.fileName.hasSuffix(".wav"))
        let copy = store.soundEffectURL(effect)
        #expect(try await Task.detached { try Data(contentsOf: copy) }.value == Data("RIFF".utf8))

        try store.update(profile.id) { $0.transitions.notes = "Hard cuts only" }
        let text = ToolHarness.textOf(ToolHarness(timeline: Fixtures.timeline()).executor.editingProfiles(["profile": "Mine"], store: store))
        #expect(text.contains(effect.fileName))
        #expect(text.contains("Hard cuts only"))

        try store.removeSoundEffect(effect.id, from: profile.id)
        #expect(store.profile(matching: profile.id)?.soundEffects.isEmpty == true)
        #expect(try await Task.detached { FileManager.default.fileExists(atPath: copy.path) }.value)
    }

    @Test func failedSoundEffectImportLeavesTheProfileUnchanged() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let profile = try store.add(EditingProfile(name: "Mine"))
        await #expect(throws: (any Error).self) {
            try await store.importSoundEffects(from: [directory.appendingPathComponent("missing.wav")], to: profile.id)
        }
        #expect(store.profile(matching: profile.id)?.soundEffects.isEmpty == true)
    }

    @Test func transitionTemplatesAreKeptApartFromTemplates() throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let profile = try store.add(EditingProfile(name: "Mine"))
        let wipe = MotionTemplate(id: "wipe", name: "Wipe", path: "wipe.html", description: "", technical: .init(width: 1920, height: 1080))
        try store.addTemplate(wipe, to: profile.id, list: \.transitions.templates)
        let saved = try #require(store.profile(matching: profile.id))
        #expect(saved.transitions.templates.map(\.templateID) == ["wipe"])
        #expect(saved.templates.isEmpty)
    }

    @Test func toolIsOfferedThroughMCPAndInTheSideChat() {
        #expect(ToolDefinitions.mcpServer.contains { $0.name == .editingProfiles })
        #expect(ToolDefinitions.inAppAgent.contains { $0.name == .editingProfiles })
    }
}
