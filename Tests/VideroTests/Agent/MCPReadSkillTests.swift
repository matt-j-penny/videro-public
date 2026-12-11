import Foundation
import MCP
import Testing
@testable import Videro

@Suite("MCP skill tools", .serialized)
@MainActor
struct MCPReadSkillTests {
    @Test func createsReadsAndRemovesSkillsWithNoProjectOpen() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("videro-mcp-skills-\(UUID().uuidString)", isDirectory: true)
        let store = SkillStore(directory: directory)
        await store.reloadSkills()
        let executor = ToolExecutor(projectProvider: { nil }, skillStore: store)

        let server = Server(name: "read-skill-test", version: "1.0.0", capabilities: .init(tools: .init(listChanged: false)))
        await MCPService.registerTools(on: server, executor: executor)
        let transports = await InMemoryTransport.createConnectedPair()
        let client = Client(name: "read-skill-test", version: "1.0.0")
        try await server.start(transport: transports.server)
        do {
            _ = try await client.connect(transport: transports.client)
            let names = Set(try await client.listTools().tools.map(\.name))
            #expect(names.contains("read_skill"))
            #expect(names.contains("manage_skills"))

            let created = try Self.json(try await client.callTool(name: "manage_skills", arguments: [
                "action": .string("create"), "name": .string("Rough Cut"),
                "description": .string("Use for rough cuts."), "instructions": .string("Cut bad takes."),
            ]))
            let skill = try #require(created["skill"] as? [String: Any])
            let id = try #require(skill["id"] as? String)
            #expect(created["status"] as? String == "created")

            let listing = try Self.json(try await client.callTool(name: "read_skill", arguments: [:]))
            let skills = try #require(listing["skills"] as? [[String: Any]])
            #expect(skills.map { $0["id"] as? String } == [id])
            #expect(skills.first?["description"] as? String == "Use for rough cuts.")

            let body = try await client.callTool(name: "read_skill", arguments: ["id": .string(id)])
            #expect(body.isError != true)
            guard case .text(let text, _, _) = body.content.first else { throw CocoaError(.coderReadCorrupt) }
            #expect(text == "Cut bad takes.")

            #expect(try await client.callTool(name: "read_skill", arguments: ["id": .string("missing")]).isError == true)
            #expect(try await client.callTool(name: "read_skill", arguments: ["skill": .string(id)]).isError == true)
            let removed = try Self.json(try await client.callTool(name: "manage_skills", arguments: [
                "action": .string("remove"), "id": .string(id),
            ]))
            #expect(removed["status"] as? String == "removed")
            #expect(try await client.callTool(name: "read_skill", arguments: ["id": .string(id)]).isError == true)
        } catch {
            await server.stop()
            await client.disconnect()
            await Self.remove(directory)
            throw error
        }
        await server.stop()
        await client.disconnect()
        await Self.remove(directory)
    }

    private static func json(_ result: (content: [Tool.Content], isError: Bool?)) throws -> [String: Any] {
        #expect(result.isError != true)
        guard case .text(let text, _, _) = result.content.first else { throw CocoaError(.coderReadCorrupt) }
        return try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    @concurrent
    private static func remove(_ directory: URL) async {
        try? FileManager.default.removeItem(at: directory)
    }
}
