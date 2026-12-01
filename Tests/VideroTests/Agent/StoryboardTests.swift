import Foundation
import MCP
import Testing
@testable import Videro

@Suite("Storyboard writer")
struct StoryboardWriterTests {
    private let words = ["So", "here's", "the", "thing:", "AI", "won't", "replace", "you."].enumerated().map {
        StoryboardWord(text: $0.element, startFrame: $0.offset * 10, endFrame: $0.offset * 10 + 8)
    }

    private func context() -> StoryboardContext {
        StoryboardContext(timelineId: "t", totalFrames: 100, words: words,
                          templateIds: ["snatch-section-title"])
    }

    private func draft(cues: [String]? = nil, part: String? = nil, replaces: String? = nil,
                       template: String? = nil, layout: String? = nil, overlay: String = "<div>Hi</div>",
                       zoom: [Double]? = nil) -> StoryboardWriteRequest.Draft {
        .init(part: part, replaces: replaces, fresh: nil, title: "Idea", template: template, layout: layout,
              overlay: overlay, zoom: zoom, cues: cues)
    }

    private func create(_ drafts: [StoryboardWriteRequest.Draft], start: Int = 0, end: Int = 80) throws -> StoryboardWriteResult {
        try StoryboardWriter.apply(
            StoryboardWriteRequest(parts: [.init(startFrame: start, endFrame: end, intent: "hook", options: drafts)]),
            to: nil, context: context())
    }

    @Test func cueMatchesSpokenPhraseIgnoringCaseAndPunctuation() {
        #expect(StoryboardWriter.cueFrame("the THING", in: 0..<80, words: words) == 20)
        #expect(StoryboardWriter.cueFrame("won't replace you", in: 0..<80, words: words) == 50)
        #expect(StoryboardWriter.cueFrame("", in: 30..<80, words: words) == 30)
        #expect(StoryboardWriter.cueFrame("the thing", in: 30..<80, words: words) == nil)
    }

    @Test func createAssignsIdsRoundsAndLine() throws {
        let result = try create([draft(cues: ["AI"]), draft()])
        let part = try #require(result.board.parts.first)
        #expect(result.createdParts == ["B1"])
        #expect(part.options.map(\.id) == ["B1-1", "B1-2"])
        #expect(part.options.allSatisfy { $0.round == 1 })
        #expect(part.line == "So here's the thing: AI won't replace you.")
    }

    @Test func revisionsTakeTheNextRoundAndNeverReuseIds() throws {
        let board = try create([draft()]).board
        let result = try StoryboardWriter.apply(
            StoryboardWriteRequest(options: [draft(part: "B1", replaces: "B1-1"), draft(part: "B1")]),
            to: board, context: context())
        #expect(result.board.parts[0].options.map(\.id) == ["B1-1", "B1-2", "B1-3"])
        #expect(result.board.parts[0].options.map(\.round) == [1, 2, 2])
        #expect(result.board.parts[0].replacement(of: "B1-1")?.id == "B1-2")
    }

    @Test(arguments: [
        ("cue not said", StoryboardWriteRequest.Draft(part: nil, replaces: nil, fresh: nil, title: "x", template: nil, layout: nil, overlay: "", zoom: nil, cues: ["robots"])),
        ("unknown template", .init(part: nil, replaces: nil, fresh: nil, title: "x", template: "nope", layout: nil, overlay: "", zoom: nil, cues: nil)),
        ("empty title", .init(part: nil, replaces: nil, fresh: nil, title: "  ", template: nil, layout: nil, overlay: "", zoom: nil, cues: nil)),
        ("zoom outside canvas", .init(part: nil, replaces: nil, fresh: nil, title: "x", template: nil, layout: nil, overlay: "", zoom: [0.5, 0, 0.6, 0.5], cues: nil)),
    ])
    func invalidOptionIsRejected(_ name: String, _ bad: StoryboardWriteRequest.Draft) {
        #expect(throws: ToolError.self, "\(name)") {
            try StoryboardWriter.apply(
                StoryboardWriteRequest(parts: [.init(startFrame: 0, endFrame: 80, intent: "hook", options: [bad])]),
                to: nil, context: context())
        }
    }

    @Test(arguments: [(-1, 10), (10, 10), (50, 101)])
    func rangeOutsideTimelineIsRejected(start: Int, end: Int) {
        #expect(throws: ToolError.self) { try create([draft()], start: start, end: end) }
    }

    @Test(arguments: [
        "<script>alert(1)</script>",
        "<img src=x>",
        "<div onclick=\"x\">",
        "<div style=\"background:url(https://x.test/a.png)\">",
        "<style>@import 'x.css';</style>",
        "<a href=\"https://x.test\">x</a>",
        "<iframe></iframe>",
    ])
    func activeOverlayIsRejected(_ html: String) {
        #expect(throws: ToolError.self) { try StoryboardWriter.checkOverlay(html, path: "overlay") }
    }

    @Test func staticOverlayIsAccepted() throws {
        try StoryboardWriter.checkOverlay(
            ##"<style>.t{position:absolute;left:80px;color:#fff}</style><div class="t">AI won't replace you</div><svg><use href="#a"/></svg>"##,
            path: "overlay")
    }

    @Test func failedWriteLeavesTheBoardUnchanged() throws {
        let board = try create([draft()]).board
        #expect(throws: ToolError.self) {
            try StoryboardWriter.apply(
                StoryboardWriteRequest(options: [draft(part: "B1"), draft(cues: ["robots"], part: "B1")]),
                to: board, context: context())
        }
        #expect(board.parts[0].options.count == 1)
    }

    @Test func boardOnAnotherTimelineNeedsStartOver() throws {
        var board = try create([draft()]).board
        board.timelineId = "other"
        let request = StoryboardWriteRequest(parts: [.init(startFrame: 0, endFrame: 20, intent: "x", options: [draft()])])
        #expect(throws: ToolError.self) { try StoryboardWriter.apply(request, to: board, context: context()) }
        var restart = request
        restart.startOver = true
        #expect(try StoryboardWriter.apply(restart, to: board, context: context()).board.parts.map(\.id) == ["B1"])
    }

    @Test func acceptingAnOptionClearsTheOtherAcceptInItsPart() throws {
        var board = try create([draft(), draft()]).board
        board.setVerdict(.accept, for: "B1-1")
        board.setVerdict(.accept, for: "B1-2")
        #expect(board.parts[0].options.map(\.verdict) == [nil, .accept])
    }

    @Test func answeredCommentsLeaveThePendingJobs() throws {
        var board = try create([draft()]).board
        board.setVerdict(.revise, for: "B1-1")
        #expect(board.pendingJobs == [StoryboardJob(partId: "B1", optionId: "B1-1", verdict: .revise)])
        board = try StoryboardWriter.apply(StoryboardWriteRequest(options: [draft(part: "B1", replaces: "B1-1")]),
                                           to: board, context: context()).board
        #expect(board.pendingJobs.isEmpty)
    }

    @Test func zoomCentresTheBoxWithoutShowingPastTheEdge() {
        let size = CGSize(width: 100, height: 100)
        #expect(StoryboardZoom(x: 0.25, y: 0.25, width: 0.5, height: 0.5).offset(in: size) == CGSize(width: -50, height: -50))
        #expect(StoryboardZoom(x: 0, y: 0, width: 0.5, height: 0.5).offset(in: size) == .zero)
        #expect(StoryboardZoom(x: 0.5, y: 0.5, width: 0.5, height: 0.5).offset(in: size) == CGSize(width: -100, height: -100))
    }
}

@Suite("MCP storyboard")
@MainActor
struct MCPStoryboardTests {
    @Test func writesReadsAndAnswersCommentsThroughMCP() async throws {
        let harness = ToolHarness(timeline: Fixtures.timeline(tracks: [
            Fixtures.videoTrack(clips: [Fixtures.clip(id: "clip", start: 0, duration: 300)])
        ]))
        let server = Server(name: "storyboard-test", version: "1.0.0", capabilities: .init(tools: .init(listChanged: false)))
        await MCPService.registerTools(on: server, executor: harness.executor)
        let transports = await InMemoryTransport.createConnectedPair()
        let client = Client(name: "storyboard-test", version: "1.0.0")
        try await server.start(transport: transports.server)
        defer { Task { await server.stop(); await client.disconnect() } }
        _ = try await client.connect(transport: transports.client)

        let (tools, _) = try await client.listTools()
        #expect(tools.contains { $0.name == "write_storyboard" })
        #expect(tools.contains { $0.name == "get_storyboard" })

        let option: Value = .object(["title": .string("Title card"), "overlay": .string("<div>Hook</div>"),
                                     "template": .string("snatch-section-title")])
        let created = try json(try await client.callTool(name: "write_storyboard", arguments: [
            "parts": .array([.object(["startFrame": .int(0), "endFrame": .int(90), "intent": .string("hook"),
                                      "options": .array([option])])]),
        ]))
        #expect((created["created"] as? [String: Any])?["options"] as? [String] == ["B1-1"])
        #expect(harness.editor.showStoryboard)

        let badCue = try await client.callTool(name: "write_storyboard", arguments: [
            "options": .array([.object(["part": .string("B1"), "title": .string("x"), "overlay": .string(""),
                                        "cues": .array([.string("never said")])])]),
        ])
        #expect(badCue.isError == true)
        #expect(harness.editor.storyboard?.parts[0].options.count == 1)

        harness.editor.toggleStoryboardVerdict(.revise, for: "B1-1")
        harness.editor.setStoryboardNote("Make it bigger", for: "B1-1")
        let review = try json(try await client.callTool(name: "get_storyboard"))
        let jobs = try #require(review["jobs"] as? [[String: Any]])
        #expect(jobs.first?["action"] as? String == "revise")
        #expect(jobs.first?["note"] as? String == "Make it bigger")

        _ = try json(try await client.callTool(name: "write_storyboard", arguments: [
            "options": .array([.object(["part": .string("B1"), "replaces": .string("B1-1"),
                                        "title": .string("Bigger"), "overlay": .string("<div>HOOK</div>")])]),
        ]))
        let after = try json(try await client.callTool(name: "get_storyboard"))
        #expect((after["jobs"] as? [Any])?.isEmpty == true)
        #expect(harness.editor.projectFileSnapshot().storyboard?.parts[0].options.map(\.round) == [1, 2])
    }

    private func json(_ result: (content: [Tool.Content], isError: Bool?)) throws -> [String: Any] {
        #expect(result.isError != true)
        guard case .text(let text, _, _)? = result.content.first else { throw ToolError("no text content") }
        return try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }
}
