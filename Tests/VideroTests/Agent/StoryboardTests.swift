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

    private let brief = Storyboard(timelineId: "t", directions: [
        StoryboardDirection(id: "D1", startFrame: 20, endFrame: 38, line: "the thing:", instruction: "", template: "snatch-section-title"),
    ])

    private func directed(_ parts: [StoryboardWriteRequest.NewPart], to board: Storyboard? = nil, startOver: Bool? = nil) throws -> StoryboardWriteResult {
        try StoryboardWriter.apply(StoryboardWriteRequest(startOver: startOver, parts: parts), to: board ?? brief, context: context())
    }

    private func part(_ start: Int = 10, _ end: Int = 40, direction: String? = "D1",
                      template: String? = "snatch-section-title") -> StoryboardWriteRequest.NewPart {
        .init(startFrame: start, endFrame: end, intent: "x", direction: direction, options: [draft(template: template)])
    }

    @Test func partAnsweringADirectionIsLinked() throws {
        let board = try directed([part()]).board
        #expect(board.part(answering: "D1")?.id == "B1")
    }

    @Test(arguments: [
        ("no part for D1", [StoryboardWriteRequest.NewPart(startFrame: 10, endFrame: 40, intent: "x", direction: nil, options: [])]),
        ("does not cover D1", [.init(startFrame: 25, endFrame: 40, intent: "x", direction: "D1", options: [])]),
        ("wrong template", [.init(startFrame: 10, endFrame: 40, intent: "x", direction: "D1", options: [])]),
        ("unknown direction", [.init(startFrame: 10, endFrame: 40, intent: "x", direction: "D9", options: [])]),
        ("two parts for D1", [.init(startFrame: 10, endFrame: 40, intent: "x", direction: "D1", options: []),
                              .init(startFrame: 0, endFrame: 50, intent: "x", direction: "D1", options: [])]),
    ])
    func directionRulesAreEnforced(_ name: String, _ shapes: [StoryboardWriteRequest.NewPart]) {
        let parts = shapes.map { shape in
            var part = shape
            part.options = [draft(template: name == "wrong template" ? nil : "snatch-section-title")]
            return part
        }
        #expect(throws: ToolError.self, "\(name)") { try directed(parts) }
    }

    @Test func staleDirectionCannotBeAnswered() {
        var board = brief
        board.directions[0].line = "the thing"
        #expect(throws: ToolError.self) { try directed([part()], to: board) }
    }

    @Test func directionsOnlyRefusesPartsWithoutADirection() throws {
        var board = brief
        board.directionsOnly = true
        #expect(throws: ToolError.self) { try directed([part(), part(50, 70, direction: nil, template: nil)], to: board) }
        board.directionsOnly = false
        #expect(try directed([part(), part(50, 70, direction: nil, template: nil)], to: board).board.parts.count == 2)
    }

    @Test func removingADirectionsPartIsRefused() throws {
        let board = try directed([part()]).board
        #expect(throws: ToolError.self) {
            try StoryboardWriter.apply(StoryboardWriteRequest(removeParts: ["B1"]), to: board, context: context())
        }
    }

    @Test func startingOverKeepsTheBriefOnlyOnItsTimeline() throws {
        var board = try directed([part()]).board
        board.directionsOnly = true
        let restarted = try directed([part()], to: board, startOver: true).board
        #expect(restarted.directions == brief.directions)
        #expect(restarted.directionsOnly)
        #expect(restarted.parts.map(\.id) == ["B1"])
        board.timelineId = "other"
        let moved = try directed([part(direction: nil, template: nil)], to: board, startOver: true).board
        #expect(moved.directions.isEmpty)
        #expect(!moved.directionsOnly)
    }

    @Test func zoomCentresTheBoxWithoutShowingPastTheEdge() {
        let size = CGSize(width: 100, height: 100)
        #expect(StoryboardZoom(x: 0.25, y: 0.25, width: 0.5, height: 0.5).offset(in: size) == CGSize(width: -50, height: -50))
        #expect(StoryboardZoom(x: 0, y: 0, width: 0.5, height: 0.5).offset(in: size) == .zero)
        #expect(StoryboardZoom(x: 0.5, y: 0.5, width: 0.5, height: 0.5).offset(in: size) == CGSize(width: -100, height: -100))
    }
}

@Suite("Storyboard brief")
@MainActor
struct StoryboardBriefTests {
    private let words = ["So", "here's", "the", "thing:", "AI"].enumerated().map {
        StoryboardWord(text: $0.element, startFrame: $0.offset * 10, endFrame: $0.offset * 10 + 8)
    }

    @Test(arguments: [
        (NSRange(location: 0, length: 0), 0...0),
        (NSRange(location: 2, length: 0), 0...0),
        (NSRange(location: 5, length: 0), 1...1),
        (NSRange(location: 1, length: 7), 0...1),
        (NSRange(location: 4, length: 9), 1...2),
        (NSRange(location: 4, length: 11), 1...3),
    ])
    func selectionSnapsToWholeWords(_ selection: NSRange, _ expected: ClosedRange<Int>) {
        let text = TranscriptText(words: words)
        #expect(text.string == "So here's the thing: AI")
        #expect(TranscriptText.words(in: selection, wordRanges: text.wordRanges) == expected)
    }

    @Test func eachSentenceStartsOnANewLine() {
        let sentences = ["Hi.", "Is", "it", "“done?”", "Yes!", "Go", "on…", "end"].enumerated().map {
            StoryboardWord(text: $0.element, startFrame: $0.offset * 10, endFrame: $0.offset * 10 + 8)
        }
        let text = TranscriptText(words: sentences)
        #expect(text.string == "Hi.\nIs it “done?”\nYes!\nGo on…\nend")
        #expect(text.wordRanges.map { (text.string as NSString).substring(with: $0) } == sentences.map(\.text))
    }

    @Test func selectionOfOnlySpaceSelectsNoWord() {
        #expect(TranscriptText.words(in: NSRange(location: 2, length: 1), wordRanges: TranscriptText(words: words).wordRanges) == nil)
    }

    @Test func directionTakesTheSpokenLineAndRefusesOverlaps() throws {
        let editor = ToolHarness(timeline: Fixtures.timeline(tracks: [])).editor
        #expect(editor.addStoryboardDirection(over: 20..<38, words: words, instruction: "  Big title ") == nil)
        let direction = try #require(editor.storyboard?.directions.first)
        #expect(direction.id == "D1")
        #expect(direction.line == "the thing:")
        #expect(direction.instruction == "Big title")
        #expect(StoryboardBriefView.wordRange(of: direction, in: words) == 2...3)
        #expect(editor.addStoryboardDirection(over: 30..<48, words: words, instruction: "x") != nil)
        #expect(editor.addStoryboardDirection(over: 0..<8, words: words, instruction: " ") != nil)
        #expect(editor.addStoryboardDirection(over: 9..<10, words: words, instruction: "x") != nil)
        #expect(editor.storyboard?.directions.count == 1)
    }

    @Test func directionNeedsADescriptionOrATemplate() throws {
        let editor = ToolHarness(timeline: Fixtures.timeline(tracks: [])).editor
        #expect(editor.addStoryboardDirection(over: 0..<8, words: words, instruction: " ") != nil)
        #expect(editor.addStoryboardDirection(over: 0..<8, words: words, instruction: " ", template: "lower-third") == nil)
        let direction = try #require(editor.storyboard?.directions.first)
        #expect(direction.template == "lower-third")
        #expect(direction.instruction.isEmpty)
    }

    @Test func directionsCannotChangeOnceTheBoardHasParts() {
        let editor = ToolHarness(timeline: Fixtures.timeline(tracks: [])).editor
        editor.storyboard = Storyboard(timelineId: editor.activeTimelineId, parts: [
            StoryboardPart(id: "B1", startFrame: 0, endFrame: 10, intent: "x", line: "So", options: []),
        ])
        #expect(editor.addStoryboardDirection(over: 20..<38, words: words, instruction: "x") != nil)
        #expect(editor.storyboard?.directions.isEmpty == true)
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
        #expect(harness.editor.storyboardSheet == .board)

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

    @Test func directionsMustBeAnsweredThroughMCP() async throws {
        let harness = ToolHarness(timeline: Fixtures.timeline(tracks: [
            Fixtures.videoTrack(clips: [Fixtures.clip(id: "clip", start: 0, duration: 300)])
        ]))
        harness.editor.storyboard = Storyboard(timelineId: harness.editor.activeTimelineId, directions: [
            StoryboardDirection(id: "D1", startFrame: 30, endFrame: 60, line: "", instruction: "Big number",
                                template: "snatch-section-title"),
        ])
        let server = Server(name: "storyboard-test", version: "1.0.0", capabilities: .init(tools: .init(listChanged: false)))
        await MCPService.registerTools(on: server, executor: harness.executor)
        let transports = await InMemoryTransport.createConnectedPair()
        let client = Client(name: "storyboard-test", version: "1.0.0")
        try await server.start(transport: transports.server)
        defer { Task { await server.stop(); await client.disconnect() } }
        _ = try await client.connect(transport: transports.client)

        let brief = try json(try await client.callTool(name: "get_storyboard"))
        let listed = try #require((brief["directions"] as? [[String: Any]])?.first)
        #expect(listed["instruction"] as? String == "Big number")
        #expect(listed["coveredBy"] == nil)

        func part(direction: String?, template: String) -> Value {
            var fields: [String: Value] = [
                "startFrame": .int(20), "endFrame": .int(70), "intent": .string("stat"),
                "options": .array([.object(["title": .string("Stat"), "overlay": .string("<div>9</div>"),
                                            "template": .string(template)])]),
            ]
            if let direction { fields["direction"] = .string(direction) }
            return .object(fields)
        }
        for refused in [part(direction: nil, template: "snatch-section-title"), part(direction: "D1", template: "nope")] {
            let result = try await client.callTool(name: "write_storyboard", arguments: ["parts": .array([refused])])
            #expect(result.isError == true)
        }
        #expect(harness.editor.storyboard?.parts.isEmpty == true)

        _ = try json(try await client.callTool(name: "write_storyboard", arguments: [
            "parts": .array([part(direction: "D1", template: "snatch-section-title")]),
        ]))
        let answered = try json(try await client.callTool(name: "get_storyboard"))
        #expect((answered["directions"] as? [[String: Any]])?.first?["coveredBy"] as? String == "B1")
        #expect((answered["parts"] as? [[String: Any]])?.first?["direction"] as? String == "D1")

        harness.editor.storyboard?.directionsOnly = true
        let extra = try await client.callTool(name: "write_storyboard", arguments: [
            "parts": .array([.object(["startFrame": .int(100), "endFrame": .int(150), "intent": .string("x"),
                                      "options": .array([.object(["title": .string("x"), "overlay": .string("")])])])]),
        ])
        #expect(extra.isError == true)
        #expect(harness.editor.projectFileSnapshot().storyboard?.parts.map(\.id) == ["B1"])
    }

    private func json(_ result: (content: [Tool.Content], isError: Bool?)) throws -> [String: Any] {
        #expect(result.isError != true)
        guard case .text(let text, _, _)? = result.content.first else { throw ToolError("no text content") }
        return try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }
}
