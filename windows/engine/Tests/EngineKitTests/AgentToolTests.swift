import Foundation
import Testing
@testable import EngineKit
import VideroCore

@Suite("Engine agent tools")
struct AgentToolTests {
    private struct Fixture {
        let url: URL
        let transcripts: URL
        let timelineId: String
        var engine = Engine()

        init() throws {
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
                                                   source: .project(relativePath: "media/talk.m4a"), duration: 10, hasAudio: true)]
            try JSONEncoder().encode(manifest).write(to: url.appendingPathComponent(ProjectPackage.manifestFilename))
            _ = engine.handle(line: Self.line(["id": 1, "command": "open", "path": url.path]))
        }

        static func line(_ fields: [String: Any]) -> String {
            String(decoding: try! JSONSerialization.data(withJSONObject: fields), as: UTF8.self)
        }

        mutating func call(_ tool: String, _ arguments: [String: Any] = [:]) -> EngineResponse {
            engine.handle(line: Self.line([
                "id": 2, "command": "callTool", "tool": tool, "timelineId": timelineId, "frame": 0,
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
        var fixture = try Fixture()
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
}
