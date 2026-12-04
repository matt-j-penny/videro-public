import Foundation
import MCP
import Testing
@testable import Videro

@Suite("MCP templates on the timeline")
@MainActor
struct MCPTemplateTests {
    private static let templateId = "lower-third-icon-glow-overlay"

    @Test func addsEditsAndUndoesATemplateWithItsSounds() async throws {
        let harness = ToolHarness(timeline: Fixtures.timeline(tracks: [Fixtures.videoTrack(clips: [])]))
        let undoManager = UndoManager()
        harness.editor.undo.attach(undoManager)
        let (server, client) = try await connect(harness)
        defer { Task { await server.stop(); await client.disconnect() } }
        let fps = harness.editor.timeline.fps

        let (tools, _) = try await client.listTools()
        #expect(tools.contains { $0.name == "add_template" } && tools.contains { $0.name == "edit_template" })

        let added = try json(try await client.callTool(name: "add_template", arguments: [
            "templateId": .string(Self.templateId), "startFrame": .int(30),
        ]))
        let shortId = try #require(added["clipId"] as? String)
        let soundIds = try #require(added["soundClipIds"] as? [String])
        let clip = try #require(harness.editor.timeline.tracks.flatMap(\.clips).first { $0.id.hasPrefix(shortId) })
        let clipId = clip.id
        #expect(clip.mediaType == .template && clip.startFrame == 30 && clip.durationFrames == 5 * fps)
        #expect(soundIds.count == 3)
        let sounds = harness.editor.timeline.tracks.flatMap(\.clips).filter { clip in soundIds.contains { clip.id.hasPrefix($0) } }
        #expect(sounds.count == 3)
        #expect(sounds.allSatisfy { $0.mediaType == .audio && $0.linkGroupId == clip.linkGroupId && clip.linkGroupId != nil })
        #expect(sounds.map(\.startFrame).min() == 30 + Int((0.88 * Double(fps)).rounded()))

        let inspected = try await client.callTool(name: "inspect_media", arguments: [
            "mediaRef": .string(clip.mediaRef), "clipId": .string(shortId), "maxFrames": .int(2),
        ])
        #expect(inspected.isError != true)
        #expect(inspected.content.filter { if case .image = $0 { true } else { false } }.count == 2)
        if case .text(let metaText, _, _)? = inspected.content.last {
            let meta = try #require(JSONSerialization.jsonObject(with: Data(metaText.utf8)) as? [String: Any])
            #expect(meta["templateId"] as? String == Self.templateId)
            #expect((meta["sounds"] as? [Any])?.count == 3)
        } else {
            Issue.record("inspect_media returned no metadata")
        }

        let read = try json(try await client.callTool(name: "edit_template", arguments: ["clipId": .string(shortId)]))
        let html = try #require(read["html"] as? String)
        #expect(html.contains("Move faster with one clear system") && html.contains("videro-template"))

        let edited = html.replacingOccurrences(of: "Move faster with one clear system", with: "Ship it today")
        let updated = try json(try await client.callTool(name: "edit_template", arguments: [
            "clipId": .string(shortId), "html": .string(edited),
        ]))
        #expect(updated["status"] as? String == "updated")
        #expect(harness.editor.clipFor(id: clipId)?.templatePage?.contains("Ship it today") == true)
        #expect(harness.editor.timeline.templateSoundClipIds(of: clipId).count == 3)
        let unchanged = try json(try await client.callTool(name: "edit_template", arguments: [
            "clipId": .string(shortId), "html": .string(edited),
        ]))
        #expect(unchanged["status"] as? String == "unchanged")

        #expect((try await client.callTool(name: "undo")).isError != true)
        #expect(harness.editor.clipFor(id: clipId)?.templatePage == nil)
        #expect((try await client.callTool(name: "undo")).isError != true)
        #expect(harness.editor.clipFor(id: clipId) == nil)
        #expect(!harness.editor.mediaAssets.contains { $0.type == .template })
        withExtendedLifetime(undoManager) {}
    }

    @Test func refusesUnknownTemplatesAndNonTemplateClips() async throws {
        let video = Fixtures.clip(id: "video", start: 0, duration: 30)
        let harness = ToolHarness(timeline: Fixtures.timeline(tracks: [Fixtures.videoTrack(clips: [video])]))
        let (server, client) = try await connect(harness)
        defer { Task { await server.stop(); await client.disconnect() } }

        #expect((try await client.callTool(name: "add_template", arguments: ["templateId": .string("no-such-template")])).isError == true)
        #expect((try await client.callTool(name: "add_template", arguments: [
            "templateId": .string(Self.templateId), "startFrame": .int(-1),
        ])).isError == true)
        #expect((try await client.callTool(name: "edit_template", arguments: ["clipId": .string("video")])).isError == true)
        #expect(harness.editor.timeline.tracks.flatMap(\.clips).map(\.id) == ["video"])
    }

    private func connect(_ harness: ToolHarness) async throws -> (Server, Client) {
        let server = Server(name: "template-test", version: "1.0.0", capabilities: .init(tools: .init(listChanged: false)))
        await MCPService.registerTools(on: server, executor: harness.executor)
        let transports = await InMemoryTransport.createConnectedPair()
        let client = Client(name: "template-test", version: "1.0.0")
        try await server.start(transport: transports.server)
        _ = try await client.connect(transport: transports.client)
        return (server, client)
    }

    private func json(_ result: (content: [Tool.Content], isError: Bool?)) throws -> [String: Any] {
        guard case .text(let text, _, _) = result.content.first else { throw CocoaError(.coderReadCorrupt) }
        #expect(result.isError != true, "\(text)")
        return try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }
}
