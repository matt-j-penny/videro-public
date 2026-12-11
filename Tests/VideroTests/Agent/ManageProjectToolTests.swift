import AppKit
import Foundation
import Testing
@testable import Videro

@Suite("manage_project tool", .serialized)
@MainActor
struct ManageProjectToolTests {
    @Test func replacesIndividualProjectTools() throws {
        let names = Set(ToolDefinitions.mcpServer.map { $0.name.rawValue })

        #expect(names.contains("manage_project"))
        #expect(!names.contains("get_projects"))
        #expect(!names.contains("open_project"))
        #expect(!names.contains("new_project"))
        #expect(!names.contains("close_project"))

        let tool = try #require(ToolDefinitions.mcpServer.first { $0.name == .manageProject })
        let properties = try #require(tool.inputSchema["properties"] as? [String: [String: Any]])
        let action = try #require(properties["action"])
        let actions = try #require(action["enum"] as? [String])
        let aspectRatio = try #require(properties["aspectRatio"])
        #expect(actions == ["list", "open", "create", "close"])
        #expect(!actions.contains("delete"))
        #expect(aspectRatio["type"] as? String == "string")
        #expect(aspectRatio["enum"] == nil)
    }

    @Test func rejectsDeleteAndActionSpecificFields() async {
        let harness = ToolHarness()

        let delete = await harness.runRaw("manage_project", args: ["action": "delete"])
        #expect(delete.isError)
        #expect(ToolHarness.textOf(delete).contains("Unknown project action"))

        let invalidList = await harness.runRaw("manage_project", args: ["action": "list", "name": "Example"])
        #expect(invalidList.isError)
        #expect(ToolHarness.textOf(invalidList).contains("Allowed: none"))
    }

    @Test func rejectsInvalidAndConflictingSelectors() async {
        let harness = ToolHarness()
        let cases: [[String: Any]] = [
            ["action": "open"],
            ["action": "open", "name": "A", "path": "/tmp/A.videro"],
            ["action": "close", "id": "A", "path": "/tmp/A.videro"],
            ["action": "open", "name": ""],
            ["action": "close", "path": "   "],
            ["action": "open", "id": "not-a-project-id"],
            ["action": "create", "name": 42],
        ]

        for args in cases {
            let result = await harness.runRaw("manage_project", args: args)
            #expect(result.isError, "Expected rejection for \(args)")
        }
    }

    @Test func mcpSessionEditsItsProjectWhileAnotherIsInFront() async {
        let first = VideoProject()
        first.editorViewModel.timeline.name = "First Session"
        let second = VideoProject()
        let controller = NSDocumentController.shared
        controller.addDocument(first)
        defer {
            controller.removeDocument(first)
            controller.removeDocument(second)
        }

        var visible: VideoProject? = first
        let service = MCPService(projectProvider: { visible })
        let firstSession = service.makeSessionToolExecutor()
        #expect(ToolHarness.textOf(await firstSession.execute(name: "get_timeline", args: [:])).contains("First Session"))

        controller.addDocument(second)
        visible = second
        #expect(ToolHarness.textOf(await firstSession.execute(name: "get_timeline", args: [:])).contains("First Session"))
        #expect(!(await firstSession.execute(name: "create_timeline", args: ["name": "Background"])).isError)
        #expect(first.editorViewModel.timelines.contains { $0.name == "Background" })
        #expect(!second.editorViewModel.timelines.contains { $0.name == "Background" })
        #expect(!(await ToolExecutor(editor: first.editorViewModel).execute(name: "create_timeline", args: ["name": "In-App"])).isError)
    }

    @Test func newMCPSessionDoesNotGuessBetweenOpenProjects() async {
        let (first, second) = (VideoProject(), VideoProject())
        let controller = NSDocumentController.shared
        controller.addDocument(first)
        controller.addDocument(second)
        defer {
            controller.removeDocument(first)
            controller.removeDocument(second)
        }

        let session = MCPService(projectProvider: { second }).makeSessionToolExecutor()
        let result = await session.execute(name: "create_timeline", args: ["name": "Guess"])

        #expect(result.isError)
        #expect(ToolHarness.textOf(result).contains("manage_project action='open'"))
        #expect(!first.editorViewModel.timelines.contains { $0.name == "Guess" })
        #expect(!second.editorViewModel.timelines.contains { $0.name == "Guess" })
    }

    @Test func editorChatSessionEditsItsEditorWhileAnotherIsInFront() async {
        let (first, second) = (VideoProject(), VideoProject())
        let controller = NSDocumentController.shared
        controller.addDocument(first)
        controller.addDocument(second)
        defer {
            controller.removeDocument(first)
            controller.removeDocument(second)
        }

        let session = MCPService(projectProvider: { first })
            .makeSessionToolExecutor(editorSessionID: second.editorViewModel.editorSessionID)

        #expect(!(await session.execute(name: "create_timeline", args: ["name": "Side Chat"])).isError)
        #expect(second.editorViewModel.timelines.contains { $0.name == "Side Chat" })
        #expect(!first.editorViewModel.timelines.contains { $0.name == "Side Chat" })
    }

    @Test func closedSessionProjectIsNotReplacedByAnotherOpenProject() async {
        let (first, second) = (VideoProject(), VideoProject())
        let controller = NSDocumentController.shared
        controller.addDocument(first)
        defer { controller.removeDocument(second) }

        let session = MCPService(projectProvider: { second }).makeSessionToolExecutor()
        #expect(!(await session.execute(name: "get_timeline", args: [:])).isError)

        controller.removeDocument(first)
        controller.addDocument(second)
        let result = await session.execute(name: "create_timeline", args: ["name": "Wrong Project"])

        #expect(result.isError)
        #expect(ToolHarness.textOf(result).contains("is closed"))
        #expect(!second.editorViewModel.timelines.contains { $0.name == "Wrong Project" })
    }

    @Test func mcpSessionActivatesOnFirstRecognizedToolCall() async {
        let executor = ToolExecutor(projectProvider: { nil })

        _ = await executor.execute(name: "get_timeline", args: [:], source: "agent")
        _ = await executor.execute(name: "not_a_videro_tool", args: [:], source: "mcp")
        #expect(!executor.mcpSessionActivation.isActivated)

        _ = await executor.execute(name: "get_timeline", args: [:], source: "mcp")
        _ = await executor.execute(name: "get_media", args: [:], source: "mcp")
        #expect(executor.mcpSessionActivation.isActivated)
    }
}
