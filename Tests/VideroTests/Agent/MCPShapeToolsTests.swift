import Foundation
import MCP
import Testing
@testable import Videro

@Suite("MCP shape tools")
@MainActor
struct MCPShapeToolsTests {
    @Test func discoveryAddReadbackRestyleNoOpValidationAndUndo() async throws {
        let footage = Fixtures.clip(id: "footage", mediaRef: "a", start: 0, duration: 90)
        let harness = ToolHarness(timeline: Fixtures.timeline(tracks: [Fixtures.videoTrack(clips: [footage])]))
        let undoManager = UndoManager()
        harness.editor.undo.attach(undoManager)
        let server = Server(name: "shape-test", version: "1.0.0", capabilities: .init(tools: .init(listChanged: false)))
        await MCPService.registerTools(on: server, executor: harness.executor)
        let transports = await InMemoryTransport.createConnectedPair()
        let client = Client(name: "shape-test", version: "1.0.0")
        try await server.start(transport: transports.server)
        do {
            _ = try await client.connect(transport: transports.client)
            let (tools, _) = try await client.listTools()
            let addShapes = try #require(tools.first { $0.name == "add_shapes" })
            let entryProperties = try #require(
                addShapes.inputSchema.objectValue?["properties"]?.objectValue?["entries"]?
                    .objectValue?["items"]?.objectValue?["properties"]?.objectValue
            )
            #expect(entryProperties["kind"]?.objectValue?["enum"]?.arrayValue?.compactMap(\.stringValue)
                == ["rectangle", "ellipse", "line"])
            #expect(tools.contains { $0.name == "update_shapes" })

            let add = try await client.callTool(name: "add_shapes", arguments: [
                "entries": .array([
                    .object(["kind": .string("rectangle"), "startFrame": .int(0), "endFrame": .int(60),
                             "width": .double(0.5), "height": .double(0.2), "fill": .string("#101010"),
                             "cornerRadius": .double(0.3)]),
                    .object(["kind": .string("line"), "startFrame": .int(0), "endFrame": .int(60),
                             "from": .array([.double(0.3), .double(0.6)]), "to": .array([.double(0.7), .double(0.6)]),
                             "fill": .string("#FF0000")]),
                ]),
            ])
            #expect(add.isError != true)
            let tracks = harness.editor.timeline.tracks
            #expect(tracks.count == 3)
            let line = try #require(tracks[0].clips.first)
            let panel = try #require(tracks[1].clips.first)
            #expect(line.shape?.kind == .line && panel.shape?.kind == .rectangle)
            #expect(tracks[2].clips.map(\.id) == ["footage"])

            let readback = try await timelineClip(client: client, clipId: panel.id)
            #expect(readback["mediaType"] as? String == "shape")
            #expect((readback["shape"] as? [String: Any])?["kind"] as? String == "rectangle")
            #expect(readback["trimStartFrame"] == nil)

            let restyle = try await client.callTool(name: "update_shapes", arguments: [
                "clipIds": .array([.string(panel.id)]), "stroke": .string("#FFFFFF"),
            ])
            #expect(restyle.isError != true)
            #expect(harness.editor.clipFor(id: panel.id)?.shape?.strokeWidth == 4)

            let repeated = try await client.callTool(name: "update_shapes", arguments: [
                "clipIds": .array([.string(panel.id)]), "stroke": .string("#FFFFFF"),
            ])
            #expect(try json(text(repeated.content))["status"] as? String == "unchanged")

            let move = try await client.callTool(name: "set_clip_properties", arguments: [
                "clipIds": .array([.string(panel.id)]),
                "transform": .object(["centerX": .double(0.25)]),
            ])
            #expect(move.isError != true)
            #expect(harness.editor.clipFor(id: panel.id)?.transform.centerX == 0.25)

            let crop = try await client.callTool(name: "set_clip_properties", arguments: [
                "clipIds": .array([.string(panel.id)]),
                "crop": .object(["left": .double(0.1)]),
            ])
            #expect(crop.isError == true)

            let invalid = try await client.callTool(name: "update_shapes", arguments: [
                "clipIds": .array([.string("footage")]), "fill": .string("#000000"),
            ])
            #expect(invalid.isError == true)

            for _ in 0..<3 { #expect((try await client.callTool(name: "undo")).isError != true) }
            #expect(harness.editor.timeline.tracks.flatMap(\.clips).map(\.id) == ["footage"])
        } catch {
            await server.stop()
            await client.disconnect()
            throw error
        }
        await server.stop()
        await client.disconnect()
    }

    private func timelineClip(client: Client, clipId: String) async throws -> [String: Any] {
        let result = try await client.callTool(name: "get_timeline")
        let payload = try json(text(result.content))
        let tracks = try #require(payload["tracks"] as? [[String: Any]])
        let clips = tracks.flatMap { $0["clips"] as? [[String: Any]] ?? [] }
        return try #require(clips.first { ($0["id"] as? String).map(clipId.hasPrefix) == true })
    }

    private func json(_ text: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    private func text(_ content: [Tool.Content]) throws -> String {
        for item in content {
            if case .text(let text, _, _) = item { return text }
        }
        throw CocoaError(.coderReadCorrupt)
    }
}
