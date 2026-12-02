import Foundation
import Testing
@testable import EngineKit
import VideroCore

@Suite("Engine project settings")
struct ProjectSettingsCommandTests {
    @Test func appliesAPresetAsOneUndoStepAndRefusesNonsense() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("settings-\(UUID().uuidString).videro")
        defer { try? FileManager.default.removeItem(at: url) }
        var engine = Engine()
        let line = { (fields: [String: Any]) in String(decoding: try! JSONSerialization.data(withJSONObject: fields), as: UTF8.self) }
        let timeline = try #require(engine.handle(line: line(["id": 1, "command": "newProject", "path": url.path])).project?.timelines.first)
        let applied = engine.handle(line: line(["id": 2, "command": "applyTimelineSettings", "timelineId": timeline.id,
                                                "fps": 25, "width": 1080, "height": 1920]))
        #expect(applied.changed == true && applied.editState?.undoActionName == "Change Project Settings")
        #expect(applied.project?.timelines.first.map { [$0.fps, $0.width, $0.height] } == [25, 1080, 1920])
        let undone = engine.handle(line: line(["id": 3, "command": "undo"]))
        #expect(undone.project?.timelines.first?.fps == timeline.fps)
        let refused = engine.handle(line: line(["id": 4, "command": "applyTimelineSettings", "timelineId": timeline.id,
                                                "fps": 0, "width": 1080, "height": 1920]))
        #expect(refused.error == "invalid_request")
    }

    @Test func qualityAndAspectKeepTheShortEdgeRulesAndPreviewsChangeNothing() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("settings-\(UUID().uuidString).videro")
        defer { try? FileManager.default.removeItem(at: url) }
        var engine = Engine()
        let line = { (fields: [String: Any]) in String(decoding: try! JSONSerialization.data(withJSONObject: fields), as: UTF8.self) }
        let id = try #require(engine.handle(line: line(["id": 1, "command": "newProject", "path": url.path])).project?.timelines.first?.id)
        let preview = engine.handle(line: line(["id": 2, "command": "applyTimelineSettings", "timelineId": id, "aspectRatio": "3:2", "preview": true]))
        #expect(preview.canvas.map { [$0.width, $0.height] } == [1620, 1080] && preview.canvas?.aspectRatioLabel == "3:2")
        #expect(preview.editState?.undoActionName == nil)
        let fourK = engine.handle(line: line(["id": 3, "command": "applyTimelineSettings", "timelineId": id, "quality": "4K"]))
        #expect(fourK.canvas.map { [$0.width, $0.height] } == [3840, 2160])
        let bad = engine.handle(line: line(["id": 4, "command": "applyTimelineSettings", "timelineId": id, "aspectRatio": "wide"]))
        #expect(bad.error == "invalid_aspect_ratio")
    }
}

@Suite("Home and Settings requests")
struct HomeTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("home-\(UUID().uuidString)", isDirectory: true)

    private func run(_ fields: [String: Any]) -> HomeReply {
        Home.handle(line: String(decoding: try! JSONSerialization.data(withJSONObject: fields), as: UTF8.self))
    }

    @Test func registersProjectsOnceNewestFirstAndRemovesThem() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let registry = folder.appendingPathComponent("project-registry.json").path
        let a = folder.appendingPathComponent("A.videro", isDirectory: true)
        try FileManager.default.createDirectory(at: a, withIntermediateDirectories: true)
        try Data([0xFF]).write(to: a.appendingPathComponent("thumbnail.jpg"))
        _ = run(["command": "registerProject", "registryPath": registry, "path": a.path])
        _ = run(["command": "registerProject", "registryPath": registry, "path": folder.appendingPathComponent("Gone.videro").path])
        let listed = try #require(run(["command": "registerProject", "registryPath": registry, "path": a.path]).projects)
        #expect(listed.map(\.name) == ["A", "Gone"])
        #expect(listed[0].accessible && listed[0].thumbnailPath != nil && !listed[1].accessible)
        let after = run(["command": "removeProjects", "registryPath": registry, "paths": [a.path]]).projects
        #expect(after?.map(\.name) == ["Gone"])
    }

    @Test func savesProfilesUnderUniqueNamesAndKeepsANameOnEmptyRename() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let encode = { (profile: EditingProfile) in try JSONSerialization.jsonObject(with: JSONEncoder().encode(profile)) }
        let first = try #require(run(["command": "saveProfile", "profilesDirectory": folder.path, "profile": try encode(EditingProfile(name: "Vlog"))]).profile)
        let second = run(["command": "saveProfile", "profilesDirectory": folder.path, "profile": try encode(EditingProfile(name: "vlog"))]).profile
        #expect(second?.name == "vlog 2")
        var renamed = first
        renamed.name = "  "
        renamed.rules = ["No zooms"]
        let saved = run(["command": "saveProfile", "profilesDirectory": folder.path, "profile": try encode(renamed)]).profile
        #expect(saved?.name == "Vlog" && saved?.rules == ["No zooms"])
        #expect(run(["command": "profiles", "profilesDirectory": folder.path]).profiles?.count == 2)
    }

    @Test func createsEditsAndDeletesUserSkillsBesideBundledOnes() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let user = folder.appendingPathComponent("user").path
        let draft: [String: Any] = ["name": "Rough Cut", "description": "Cut dead air.", "instructions": "Step one."]
        let created = run(["command": "saveSkill", "skillsDirectory": user, "skill": draft])
        #expect(created.skillId == "rough-cut")
        let again = run(["command": "saveSkill", "skillsDirectory": user, "skill": draft])
        #expect(again.skillId == "rough-cut-2")
        let edited = run(["command": "saveSkill", "skillsDirectory": user,
                          "skill": ["id": "rough-cut", "name": "Rough Cut", "description": "Cut silences.", "instructions": "Two."]])
        #expect(edited.skills?.first { $0.id == "rough-cut" }?.description == "Cut silences.")
        let refused = run(["command": "saveSkill", "skillsDirectory": user, "skill": ["name": "", "description": "x", "instructions": ""]])
        #expect(refused.error == "invalid_skill")
        #expect(run(["command": "deleteSkill", "skillsDirectory": user, "skillId": "../x"]).error == "invalid_request")
        #expect(run(["command": "deleteSkill", "skillsDirectory": user, "skillId": "rough-cut-2"]).skills?.count == 1)
    }

    @Test func writesASamplePackageAndNamesItsDownloads() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let body = #"{"title":"Demo","project":{"timelines":[]},"manifest":{"entries":[]},"downloads":[{"id":"a","relativePath":"media/a.mp4","url":"https://example.com/a.mp4"}]}"#
        #expect(run(["command": "cachedSample", "destination": folder.path, "slug": "demo/1"]).package == nil)
        let package = try #require(run(["command": "samplePackage", "body": body, "destination": folder.path, "slug": "demo/1"]).package)
        let root = folder.appendingPathComponent("demo 1/Demo.videro")
        #expect(package.packagePath == root.path)
        #expect(package.downloads.map(\.path) == [root.appendingPathComponent("media/a.mp4").path])
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(ProjectPackage.timelineFilename).path))
        #expect(run(["command": "cachedSample", "destination": folder.path, "slug": "demo/1"]).package?.packagePath == root.path)
    }

    @Test func turnsADeepgramResponseIntoACachedTranscriptOrAnError() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let out = folder.appendingPathComponent("t.json")
        let body = #"{"results":{"channels":[{"alternatives":[{"transcript":"Hi.","words":[{"word":"hi","punctuated_word":"Hi.","start":1,"end":1.5}]}]}]}}"#
        #expect(run(["command": "deepgramTranscript", "status": 200, "body": body, "offsetSeconds": 10, "outPath": out.path]).ok)
        let result = try JSONDecoder().decode(TranscriptionResult.self, from: Data(contentsOf: out))
        #expect(result.words.first?.start == 11)
        #expect(run(["command": "deepgramCheck", "status": 401, "body": ""]).error == "deepgram_rejected_key")
    }
}
