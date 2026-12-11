import Foundation
import Testing
@testable import Videro

@Suite("Claude Code chat backend")
struct ClaudeCodeClientTests {
    private func events(_ lines: [String]) -> (events: [AgentStreamEvent], parser: ClaudeCodeStreamParser) {
        var parser = ClaudeCodeStreamParser()
        let events = lines.flatMap { parser.consume(line: $0) }.map(AgentStreamEvent.textDelta)
        return (events, parser)
    }

    @Test func streamsReplyTextAsItArrives() {
        let (events, parser) = events([
            #"{"type":"system","subtype":"init","session_id":"abc-123","tools":[]}"#,
            #"{"type":"stream_event","event":{"type":"content_block_start","content_block":{"type":"text","text":""}}}"#,
            #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"Hel"}}}"#,
            #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"lo"}}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"Hello"}]}}"#,
            #"{"type":"result","subtype":"success","is_error":false,"result":"Hello","session_id":"abc-123"}"#,
        ])
        #expect(events == [.textDelta("Hel"), .textDelta("lo")])
        #expect(parser.sessionID == "abc-123")
        #expect(parser.sawResult)
        #expect(parser.failure == nil)
    }

    @Test func showsToolCallsAsALineWithoutThePrefix() {
        let (events, _) = events([
            #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"Checking."}}}"#,
            #"{"type":"stream_event","event":{"type":"content_block_start","content_block":{"type":"tool_use","id":"toolu_1","name":"mcp__videro__get_timeline","input":{}}}}"#,
            #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"input_json_delta","partial_json":"{}"}}}"#,
            #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"toolu_1","content":"{}"}]}}"#,
        ])
        #expect(events == [.textDelta("Checking."), .textDelta("\n\n_Using get_timeline…_")])
    }

    @Test func onlyToolLinesAreRecognised() {
        #expect(AgentToolLine.tool(in: AgentToolLine.markdown(tool: "get_timeline")) == "get_timeline")
        #expect(AgentToolLine.tool(in: "_Using my own words here._") == nil)
        #expect(AgentToolLine.tool(in: "Using get_timeline…") == nil)
        #expect(AgentToolLine.tool(in: "_Using …_") == nil)
    }

    @Test func foldsARunOfToolCallsIntoOneLineInFirstUseOrder() {
        #expect(AgentToolLine.markdown(tools: ["Bash"]) == "_Using Bash…_")
        #expect(AgentToolLine.markdown(tools: ["Bash", "Read", "Bash", "get_timeline", "Bash"]) == "_Using Bash ×3, Read, get_timeline…_")
    }

    @Test func separatesToolLinesAndFollowingTextByOneBlankLine() {
        let tool = { (name: String) in
            #"{"type":"stream_event","event":{"type":"content_block_start","content_block":{"type":"tool_use","id":"t","name":"mcp__videro__\#(name)","input":{}}}}"#
        }
        let text = { (text: String) in
            #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"\#(text)"}}}"#
        }
        let (events, _) = events([tool("get_timeline"), tool("get_media"), text(#"\n\n"#), text(#"\nDone."#), text(" Next.")])
        #expect(events == [
            .textDelta("_Using get_timeline…_"), .textDelta("\n\n_Using get_media…_"),
            .textDelta("\n\nDone."), .textDelta(" Next."),
        ])
    }

    @Test func neverAsksVideroToRunAToolItself() {
        let (events, _) = events([
            #"{"type":"stream_event","event":{"type":"content_block_start","content_block":{"type":"tool_use","id":"toolu_1","name":"mcp__videro__split_clips","input":{}}}}"#,
            #"{"type":"stream_event","event":{"type":"message_delta","delta":{"stop_reason":"tool_use"}}}"#,
        ])
        for event in events {
            if case .toolUseComplete = event { Issue.record("Claude Code already ran the tool; Videro must not run it again") }
            if case .messageStop = event { Issue.record("the turn ends only when Claude Code's result arrives") }
        }
    }

    @Test func reportsAFailedRun() {
        let (_, parser) = events([
            #"{"type":"result","subtype":"error_during_execution","is_error":true,"result":"Invalid API key · Please run /login"}"#,
        ])
        #expect(parser.failure == "Invalid API key · Please run /login")
    }

    @Test func ignoresLinesItDoesNotUnderstand() {
        let (events, parser) = events(["not json", #"{"type":"rate_limit_event"}"#, ""])
        #expect(events.isEmpty)
        #expect(!parser.sawResult)
    }

    @Test func startsClaudeCodeWithTheUsersToolServersApprovedButNotTheirHooks() throws {
        let settings = AgentRunSettings(model: .claudeCodeOpus, reasoningEffort: .high)
        let args = ClaudeCodeClient.arguments(system: "SYSTEM", settings: settings, resumeID: nil, editorSessionID: "editor-1")
        func value(after flag: String) -> String? { args.firstIndex(of: flag).map { args[$0 + 1] } }
        #expect(args.contains("--print"))
        #expect(value(after: "--tools") == "default")
        #expect(!args.contains("--strict-mcp-config"))
        #expect(value(after: "--setting-sources") == "user")
        #expect(value(after: "--settings")?.contains(#""disableAllHooks":true"#) == true)
        #expect(value(after: "--permission-mode") == "bypassPermissions")
        #expect(value(after: "--model") == "opus")
        #expect(value(after: "--effort") == "high")
        #expect(value(after: "--system-prompt")?.hasPrefix("SYSTEM") == true)
        #expect(value(after: "--system-prompt")?.contains("Before telling the user you can't use an outside service") == true)
        #expect(!args.contains("--resume"))
        let config = try #require(value(after: "--mcp-config"))
        #expect(config.contains("127.0.0.1:19789"))
        #expect(config.contains("?editor=editor-1"))
        let resumed = ClaudeCodeClient.arguments(system: "S", settings: settings, resumeID: "sess-1", editorSessionID: nil)
        #expect(resumed.firstIndex(of: "--resume").map { resumed[$0 + 1] } == "sess-1")
    }

    private func message(_ role: AgentRequestMessage.Role, _ text: String) -> AgentRequestMessage {
        AgentRequestMessage(role: role, content: [.content(.text(text))])
    }

    private func content(of line: Data) throws -> [[String: Any]] {
        let object = try #require(try JSONSerialization.jsonObject(with: line) as? [String: Any])
        #expect(object["type"] as? String == "user")
        let message = try #require(object["message"] as? [String: Any])
        return try #require(message["content"] as? [[String: Any]])
    }

    @Test func sendsOnlyTheNewestMessageWhenContinuingASession() throws {
        let messages = [message(.user, "first"), message(.assistant, "reply"), message(.user, "second")]
        let content = try content(of: ClaudeCodeClient.inputLine(messages: messages, includeHistory: false))
        #expect(content.count == 1)
        #expect(content[0]["text"] as? String == "second")
    }

    @Test func carriesEarlierTurnsWhenClaudeCodeHasNoSession() throws {
        let messages = [message(.user, "first"), message(.assistant, "reply"), message(.user, "second")]
        let content = try content(of: ClaudeCodeClient.inputLine(messages: messages, includeHistory: true))
        #expect(content.count == 2)
        let history = try #require(content[0]["text"] as? String)
        #expect(history.contains("User: first"))
        #expect(history.contains("Assistant: reply"))
        #expect(content[1]["text"] as? String == "second")
    }

    @Test func sendsAttachedImages() throws {
        let messages = [AgentRequestMessage(role: .user, content: [
            .content(.text("what is this?")), .image(base64: "QUJD", mediaType: "image/png"),
        ])]
        let content = try content(of: ClaudeCodeClient.inputLine(messages: messages, includeHistory: true))
        #expect(content.count == 2)
        let source = try #require(content[1]["source"] as? [String: Any])
        #expect(source["media_type"] as? String == "image/png")
        #expect(source["data"] as? String == "QUJD")
    }

    @Test func namesTheRealModelBehindEachChoice() {
        #expect(ClaudeCode.modelName(forID: "claude-opus-5-5") == "Opus 5.5")
        #expect(ClaudeCode.modelName(forID: "claude-sonnet-5") == "Sonnet 5")
        #expect(ClaudeCode.modelName(forID: "claude-fable-5-1") == "Fable 5.1")
        #expect(ClaudeCode.modelName(forID: "claude-sonnet-6-2-20270115") == "Sonnet 6.2")
        #expect(AgentModel.claudeCodeFable.claudeCodeModelAlias == "fable")
    }

    @Test func learnsANewerModelFromWhatClaudeCodeReports() throws {
        let defaults = try #require(UserDefaults(suiteName: "claude-code-test-\(UUID().uuidString)"))
        #expect(ClaudeCodeCLI.modelID(forAlias: "opus", defaults: defaults) == "claude-opus-5-5")
        var parser = ClaudeCodeStreamParser()
        _ = parser.consume(line: #"{"type":"system","subtype":"init","session_id":"s","model":"claude-opus-6"}"#)
        ClaudeCodeCLI.recordModelID(try #require(parser.modelID), forAlias: "opus", defaults: defaults)
        #expect(ClaudeCode.modelName(forID: ClaudeCodeCLI.modelID(forAlias: "opus", defaults: defaults)) == "Opus 6")
    }

    @Test func claudeCodeModelsNeedASignInNotAnAPIKey() {
        #expect(AgentModel.claudeCodeSonnet.provider == .claudeCode)
        #expect(!AgentProvider.apiKeyProviders.contains(.claudeCode))
        let route = AgentRouting.route(
            model: .claudeCodeSonnet, credentials: AgentCredentialSnapshot()
        )
        #expect(route == .unavailable)
        let signedIn = AgentRouting.route(
            model: .claudeCodeSonnet, credentials: AgentCredentialSnapshot(signedInSubscriptions: [.claudeCode])
        )
        #expect(signedIn == .claudeCode)
        let keyed = AgentRouting.route(
            model: .sonnet5, credentials: AgentCredentialSnapshot()
        )
        #expect(keyed == .unavailable)
    }

    @Test(arguments: [("/usr/bin/true", Int32(0)), ("/usr/bin/false", Int32(1))])
    func exitStatusReportsTheToolsExitCode(path: String, status: Int32) async {
        #expect(await AgentCLISignIn.exitStatus(URL(fileURLWithPath: path), arguments: []) == status)
    }

    @Test(arguments: [URL(fileURLWithPath: "/nonexistent/claude"), nil])
    func toolThatCannotStartHasNoExitStatus(executable: URL?) async {
        #expect(await AgentCLISignIn.exitStatus(executable, arguments: []) == nil)
    }

    @Test func cancellingTerminatesTheTool() async {
        let run = Task { await AgentCLISignIn.exitStatus(URL(fileURLWithPath: "/bin/sleep"), arguments: ["600"]) }
        run.cancel()
        #expect(await run.value != 0)
    }

    @Test func onlySubscriptionProvidersHaveASignInTool() {
        #expect(AgentProvider.claudeCode.subscriptionCLI?.loginArguments == ["auth", "login", "--claudeai"])
        #expect(AgentProvider.codex.subscriptionCLI?.installCommand == nil)
        #expect(AgentProvider.anthropic.subscriptionCLI == nil)
    }
}
