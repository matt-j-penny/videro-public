import Foundation
import Testing
@testable import EngineKit
import VideroCore

@Suite("Engine agent tools")
struct AgentToolTests {
    struct Fixture {
        let url: URL
        let transcripts: URL
        let timelineId: String
        var engine: Engine

        init(extraMedia: [MediaManifestEntry] = [], host: HostLink = .unavailable) throws {
            engine = Engine(host: host)
            url = FileManager.default.temporaryDirectory.appendingPathComponent("agent-\(UUID().uuidString).videro", isDirectory: true)
            transcripts = url.appendingPathComponent("transcripts", isDirectory: true)
            try FileManager.default.createDirectory(at: url.appendingPathComponent("media"), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: transcripts, withIntermediateDirectories: true)
            try Data([1]).write(to: url.appendingPathComponent("media/talk.m4a"))
            let talk = Clip(id: "talk", mediaRef: "m", mediaType: .audio, startFrame: 0, durationFrames: 300)
            let timeline = Timeline(name: "Main", fps: 30, tracks: [Track(type: .audio, clips: [talk])])
            timelineId = timeline.id
            try JSONEncoder().encode(ProjectFile(timelines: [timeline], activeTimelineId: timeline.id))
                .write(to: url.appendingPathComponent(ProjectPackage.timelineFilename))
            var manifest = MediaManifest()
            manifest.entries = [MediaManifestEntry(id: "m", name: "Talk.m4a", type: .audio,
                                                   source: .project(relativePath: "media/talk.m4a"), duration: 10, hasAudio: true)] + extraMedia
            try JSONEncoder().encode(manifest).write(to: url.appendingPathComponent(ProjectPackage.manifestFilename))
            _ = engine.handle(line: Self.line(["id": 1, "command": "open", "path": url.path]))
        }

        static func line(_ fields: [String: Any]) -> String {
            String(decoding: try! JSONSerialization.data(withJSONObject: fields), as: UTF8.self)
        }

        mutating func call(_ tool: String, _ arguments: [String: Any] = [:], on timeline: String? = nil) -> EngineResponse {
            engine.handle(line: Self.line([
                "id": 2, "command": "callTool", "tool": tool, "timelineId": timeline ?? timelineId, "frame": 0,
                "arguments": Self.line(arguments), "transcriptDirectory": transcripts.path,
            ]))
        }

        func remove() { try? FileManager.default.removeItem(at: url) }
    }

    private func json(_ response: EngineResponse) throws -> [String: Any] {
        let text = try #require(response.toolResult?.text)
        return try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    @Test func listsTheSharedToolContracts() throws {
        var engine = Engine()
        let response = engine.handle(line: Fixture.line(["id": 1, "command": "listTools"]))
        let text = try #require(response.toolsJSON)
        let tools = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [[String: Any]])
        #expect(tools.compactMap { $0["name"] as? String } == SharedToolDefinitions.all.map(\.name.rawValue))
        #expect(tools.allSatisfy { ($0["inputSchema"] as? [String: Any])?["type"] as? String == "object" })
    }

    @Test func getTimelineMatchesTheSharedReader() throws {
        var fixture = try Fixture()
        defer { fixture.remove() }
        let timeline = try json(fixture.call("get_timeline"))
        #expect(timeline["totalFrames"] as? Int == 300)
        #expect((timeline["tracks"] as? [[String: Any]])?.count == 1)
    }

    @Test func readSkillPrefersTheUsersCopy() throws {
        var fixture = try Fixture()
        defer { fixture.remove() }
        let user = fixture.url.appendingPathComponent("user-skills"), bundled = fixture.url.appendingPathComponent("bundled-skills")
        for (folder, body) in [(user, "Mine"), (bundled, "Shipped")] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("rough-cut"), withIntermediateDirectories: true)
            try "---\nname: Rough cut\ndescription: d\n---\n\(body)".write(
                to: folder.appendingPathComponent("rough-cut/SKILL.md"), atomically: true, encoding: .utf8)
        }
        let response = fixture.engine.handle(line: Fixture.line([
            "id": 3, "command": "callTool", "tool": "read_skill", "timelineId": fixture.timelineId, "frame": 0,
            "arguments": #"{"id":"rough-cut"}"#, "transcriptDirectory": fixture.transcripts.path,
            "skillDirectories": [user.path, bundled.path],
        ]))
        #expect(response.toolResult?.text == "Mine")
    }

    @Test func getMediaListsTheLibrary() throws {
        var fixture = try Fixture()
        defer { fixture.remove() }
        let media = try json(fixture.call("get_media"))
        #expect((media["assets"] as? [[String: Any]])?.map { $0["name"] as? String } == ["Talk.m4a"])
        #expect((media["timelines"] as? [[String: Any]])?.count == 1)
    }

    @Test func splitIsOneUndoableActionWithAReceipt() throws {
        var fixture = try Fixture()
        defer { fixture.remove() }
        let response = fixture.call("split_clips", ["splits": [["clipId": "talk", "atFrame": 120]]])
        #expect(response.toolResult?.isError == false && response.changed == true)
        #expect(response.editState?.undoActionName == "Split Clip (Agent)")
        #expect(try json(response)["clips"] != nil)
        #expect(response.project?.timelines[0].tracks[0].clips.count == 2)

        let undo = fixture.call("undo")
        #expect(undo.toolResult?.isError == false)
        #expect(undo.project?.timelines[0].tracks[0].clips.count == 1)
    }

    @Test func invalidArgumentsReturnAToolErrorWithoutAnEdit() throws {
        var fixture = try Fixture()
        defer { fixture.remove() }
        let response = fixture.call("split_clips", ["splits": [["clipId": "talk", "atFrame": 900]]])
        #expect(response.toolResult?.isError == true)
        #expect(response.editState?.undoActionName == nil)
    }

    @Test func transcriptToolsAskForMissingTranscriptsThenCutWords() throws {
        let host = FakeAudioHost()
        var fixture = try Fixture(host: host.link)
        defer { fixture.remove() }
        let first = fixture.call("get_transcript")
        #expect(first.error == "transcripts_required")
        let job = try #require(first.transcriptsNeeded?.first)
        #expect(job.mediaRef == "m" && job.path.hasSuffix("media/talk.m4a"))

        let words = ["So", "um", "this", "works."].enumerated().map { i, text in
            TranscriptionWord(text: text, start: Double(i), end: Double(i) + 0.8)
        }
        let transcript = TranscriptionResult(text: "So um this works.", language: nil, words: words,
                                             segments: [TranscriptionSegment(text: "So um this works.", start: 0, end: 3.8)])
        try JSONEncoder().encode(transcript).write(to: URL(fileURLWithPath: job.outPath))

        let read = try json(fixture.call("get_transcript"))
        let clip = try #require((read["clips"] as? [[String: Any]])?.first)
        #expect((clip["words"] as? [[Any]])?.count == 4)

        let cut = fixture.call("remove_words", ["matches": ["um"]])
        #expect(cut.toolResult?.isError == false, "\(cut.toolResult?.text ?? "")")
        #expect(cut.editState?.undoActionName == "Remove Words (Agent)")
        #expect((cut.project?.timelines[0].durationFrames ?? 300) < 300)
        #expect(host.callbacks.map { $0["callback"] as? String } == ["loudness"])
    }

    @Test func clipPropertiesAndMarkersAreOneUndoStepEach() throws {
        var fixture = try Fixture()
        defer { fixture.remove() }
        let volume = fixture.call("set_clip_properties", ["clipIds": ["talk"], "volumeDb": -6, "fadeOutFrames": 30])
        #expect(volume.toolResult?.isError == false, "\(volume.toolResult?.text ?? "")")
        #expect(volume.editState?.undoActionName == "Set Clip Property (Agent)")

        let marker = fixture.call("manage_markers", ["action": "create", "startFrame": 45, "name": "Check this"])
        #expect(try json(marker)["created"] != nil)
        #expect(marker.editState?.undoActionName == "Add Marker (Agent)")

        let unnamed = try json(fixture.call("manage_markers", ["action": "create", "startFrame": 90]))
        #expect((unnamed["created"] as? [String: Any])?["name"] as? String == "Marker 1")

        let bad = fixture.call("manage_markers", ["action": "create", "startFrame": -5])
        #expect(bad.toolResult?.isError == true && bad.editState?.undoActionName == "Add Marker (Agent)")
    }

    @Test(arguments: [(true, 70), (false, 100)])
    func rippleDeletesMoveMarkersOnlyWithTheRippleMarkersSetting(ripples: Bool, frame: Int) throws {
        var fixture = try Fixture()
        defer { fixture.remove() }
        _ = fixture.engine.handle(line: Fixture.line(["id": 2, "command": "setRipplesMarkers", "ripplesMarkers": ripples]))
        _ = fixture.call("manage_markers", ["action": "create", "startFrame": 100])
        let cut = fixture.call("ripple_delete_ranges", ["trackIndex": 0, "ranges": [[0, 30]]])
        #expect(cut.toolResult?.isError == false, "\(cut.toolResult?.text ?? "")")
        #expect(cut.project?.timelines[0].markers.map(\.startFrame) == [frame])
    }

    private static let portraitVideo = MediaManifestEntry(
        id: "v", name: "Shot.mov", type: .video, source: .external(absolutePath: "/missing/Shot.mov"), duration: 4,
        sourceWidth: 1080, sourceHeight: 1920, sourceFPS: 25, hasAudio: true
    )

    @Test func addClipsPlacesLinkedMediaAndMatchesTheCanvasInOneUndoStep() throws {
        var fixture = try Fixture(extraMedia: [Self.portraitVideo])
        defer { fixture.remove() }
        let response = fixture.call("add_clips", ["entries": [["mediaRef": "v", "startFrame": 30]]])
        #expect(response.toolResult?.isError == false, "\(response.toolResult?.text ?? "")")
        #expect(response.editState?.undoActionName == "Add Clip (Agent)")
        let notes = try #require(try json(response)["notes"] as? [String])
        #expect(notes.contains { $0.contains("1080×1920") } && notes.contains { $0.contains("25fps") })
        let timeline = try #require(response.project?.timelines[0])
        #expect(timeline.width == 1080 && timeline.height == 1920 && timeline.fps == 30)
        #expect(timeline.tracks.map(\.type) == ["video", "audio", "audio"])
        #expect(timeline.tracks[0].clips.first?.durationFrames == 120)

        let undo = fixture.call("undo")
        #expect(undo.project?.timelines[0].tracks.count == 1)
        #expect(undo.project?.timelines[0].width == 1920)
    }

    @Test func addClipsRejectsMixedTrackIndexesWithoutAnEdit() throws {
        var fixture = try Fixture(extraMedia: [Self.portraitVideo])
        defer { fixture.remove() }
        let response = fixture.call("add_clips", ["entries": [
            ["mediaRef": "m", "trackIndex": 0, "startFrame": 300], ["mediaRef": "v", "startFrame": 0],
        ]])
        #expect(response.toolResult?.isError == true)
        #expect(response.toolResult?.text.hasPrefix("Mixed trackIndex") == true)
        #expect(response.editState?.undoActionName == nil)
    }

    @Test func insertClipsSplitsAndRipplesAsOneUndoStep() throws {
        var fixture = try Fixture()
        defer { fixture.remove() }
        let response = fixture.call("insert_clips", ["trackIndex": 0, "atFrame": 100, "entries": [["mediaRef": "m", "durationFrames": 30]]])
        #expect(response.toolResult?.isError == false, "\(response.toolResult?.text ?? "")")
        #expect(response.editState?.undoActionName == "Insert Clip (Agent)")
        let clips = try #require(response.project?.timelines[0].tracks[0].clips)
        #expect(clips.map(\.startFrame) == [0, 100, 130] && response.project?.timelines[0].durationFrames == 330)

        let undo = fixture.call("undo")
        #expect(undo.project?.timelines[0].tracks[0].clips.count == 1)
    }

    @Test func insertClipsRejectsAnOutOfRangeTrackWithoutAnEdit() throws {
        var fixture = try Fixture()
        defer { fixture.remove() }
        let response = fixture.call("insert_clips", ["trackIndex": 4, "atFrame": 0, "entries": [["mediaRef": "m"]]])
        #expect(response.toolResult?.text == "trackIndex 4 out of range (0..0)")
        #expect(response.editState?.undoActionName == nil)
    }

    @Test func manageTracksRenamesAndMutesAsOneUndoStep() throws {
        var fixture = try Fixture()
        defer { fixture.remove() }
        let response = fixture.call("manage_tracks", ["set": [["index": 0, "name": " Dialogue ", "muted": true]]])
        #expect(response.toolResult?.isError == false, "\(response.toolResult?.text ?? "")")
        #expect(response.editState?.undoActionName == "Manage Tracks (Agent)")
        let renamed = try #require((try json(response)["renamed"] as? [[String: Any]])?.first)
        #expect(renamed["name"] as? String == "Dialogue" && renamed["changed"] as? Bool == true)
        #expect(response.project?.timelines[0].tracks[0].muted == true)

        let undo = fixture.call("undo")
        #expect(undo.project?.timelines[0].tracks[0].name == nil && undo.project?.timelines[0].tracks[0].muted == false)

        let empty = fixture.call("manage_tracks")
        #expect(empty.toolResult?.isError == true && empty.editState?.undoActionName == nil)
    }

    @Test func setProjectSettingsRescalesEveryTimelineAndUndoesAsOneStep() throws {
        var fixture = try Fixture()
        defer { fixture.remove() }
        let response = fixture.call("set_project_settings", ["fps": 60])
        #expect(response.toolResult?.isError == false, "\(response.toolResult?.text ?? "")")
        #expect(response.editState?.undoActionName == "Set Project Settings (Agent)")
        #expect(try json(response)["changed"] as? [String] == ["fps"])
        #expect(response.project?.timelines[0].fps == 60 && response.project?.timelines[0].durationFrames == 600)

        let undo = fixture.call("undo")
        #expect(undo.project?.timelines[0].fps == 30 && undo.project?.timelines[0].durationFrames == 300)

        let bad = fixture.call("set_project_settings", ["fps": 0])
        #expect(bad.toolResult?.text == "fps must be between 1 and 120 (got 0)")
        #expect(bad.editState?.undoActionName == nil)
    }

    @Test func createTimelineBringsTheCopyToTheFrontAndUndoBringsTheOriginalBack() throws {
        var fixture = try Fixture()
        defer { fixture.remove() }
        let created = fixture.call("create_timeline", ["from": fixture.timelineId, "name": "Tight"])
        #expect(created.toolResult?.isError == false, "\(created.toolResult?.text ?? "")")
        #expect(created.changed == true && created.editState?.undoActionName == "Duplicate Timeline (Agent)")
        let copyId = try #require(created.timelineId)
        #expect(copyId != fixture.timelineId)
        #expect(created.project?.activeTimelineId == copyId)
        let copy = try #require(created.project?.timelines.first { $0.id == copyId })
        #expect(copy.name == "Tight" && copy.tracks[0].clips.count == 1 && copy.tracks[0].clips[0].id != "talk")

        let back = fixture.call("set_active_timeline", ["timelineId": fixture.timelineId], on: copyId)
        #expect(back.toolResult?.isError == false && back.changed == false)
        #expect(back.timelineId == fixture.timelineId && back.project?.activeTimelineId == fixture.timelineId)
        #expect(back.editState?.undoActionName == "Duplicate Timeline (Agent)")

        _ = fixture.call("set_active_timeline", ["timelineId": copyId])
        let undo = fixture.call("undo", on: copyId)
        #expect(undo.project?.timelines.count == 1)
        #expect(undo.timelineId == fixture.timelineId && undo.project?.activeTimelineId == fixture.timelineId)
    }

    @Test func userTabSwitchesAreSavedWithoutAnUndoStep() throws {
        var fixture = try Fixture()
        defer { fixture.remove() }
        let created = try #require(fixture.call("create_timeline").timelineId)
        let switched = fixture.engine.handle(line: Fixture.line(["id": 3, "command": "activateTimeline", "timelineId": fixture.timelineId]))
        #expect(switched.ok)
        #expect(fixture.engine.projectSummary().activeTimelineId == fixture.timelineId)
        #expect(fixture.engine.editState.undoActionName == "Create Timeline (Agent)")
        let missing = fixture.engine.handle(line: Fixture.line(["id": 4, "command": "activateTimeline", "timelineId": "nope"]))
        #expect(!missing.ok && fixture.engine.projectSummary().activeTimelineId == fixture.timelineId)
        #expect(created != fixture.timelineId)
    }

    @Test(arguments: ["manage_clip_links", "swap_clip_media", "copy_clip_settings", "apply_layout", "set_speed_ramp"])
    func sharedTimelineToolsRunInTheEngine(tool: String) throws {
        var fixture = try Fixture()
        defer { fixture.remove() }
        let response = fixture.call(tool)
        #expect(response.toolResult?.isError == true)
        #expect(response.toolResult?.text.hasPrefix("Unknown tool") == false, "\(response.toolResult?.text ?? "")")
        #expect(response.editState?.undoActionName == nil)
    }
}
