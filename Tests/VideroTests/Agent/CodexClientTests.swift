import Foundation
import Testing
@testable import Videro

@Suite("Codex chat backend")
struct CodexClientTests {
    private func events(_ lines: [String]) -> (events: [AgentStreamEvent], parser: CodexStreamParser) {
        var parser = CodexStreamParser()
        let events = lines.flatMap { parser.consume(line: $0) }
        return (events, parser)
    }

    @Test func showsToolCallsAndRepliesAsParagraphs() {
        let (events, parser) = events([
            #"{"type":"thread.started","thread_id":"t-1"}"#,
            #"{"type":"turn.started"}"#,
            #"{"type":"item.completed","item":{"id":"item_0","type":"agent_message","text":"Checking."}}"#,
            #"{"type":"item.started","item":{"id":"item_1","type":"mcp_tool_call","server":"videro","tool":"get_timeline","status":"in_progress"}}"#,
            #"{"type":"item.completed","item":{"id":"item_1","type":"mcp_tool_call","server":"videro","tool":"get_timeline","status":"completed"}}"#,
            #"{"type":"item.completed","item":{"id":"item_2","type":"agent_message","text":"It is 30 fps."}}"#,
            #"{"type":"turn.completed","usage":{}}"#,
        ])
        #expect(events == [
            .textDelta("Checking."), .textDelta("\n\n_Using get_timeline…_"), .textDelta("\n\nIt is 30 fps."),
        ])
        #expect(parser.threadID == "t-1")
        #expect(parser.sawTurnEnd)
        #expect(parser.failure == nil)
    }

    @Test func reportsAFailedTurn() {
        let (_, parser) = events([#"{"type":"turn.failed","error":{"message":"usage limit reached"}}"#])
        #expect(parser.failure == "usage limit reached")
        #expect(parser.sawTurnEnd)
    }

    @Test func startsCodexReadOnlyWithViderosToolsApproved() {
        let settings = AgentRunSettings(model: .codexAstra, reasoningEffort: .high)
        let args = CodexClient.arguments(system: "SYSTEM", settings: settings, threadID: nil, imagePaths: ["/tmp/a.png"])
        #expect(args.first == "exec")
        #expect(!args.contains("resume"))
        #expect(args.contains("--json"))
        #expect(args.firstIndex(of: "-m").map { args[$0 + 1] } == "gpt-6.2-astra")
        #expect(args.contains("sandbox_mode=\"read-only\""))
        #expect(args.contains("mcp_servers.videro.url=\"http://127.0.0.1:19789/mcp\""))
        #expect(args.contains("mcp_servers.videro.default_tools_approval_mode=\"approve\""))
        #expect(args.contains("developer_instructions=\"SYSTEM\""))
        #expect(args.contains("model_reasoning_effort=\"high\""))
        #expect(args.firstIndex(of: "-i").map { args[$0 + 1] } == "/tmp/a.png")
        #expect(args.last == "-")
        let resumed = CodexClient.arguments(system: "S", settings: settings, threadID: "t-9", imagePaths: [])
        #expect(Array(resumed.prefix(3)) == ["exec", "resume", "t-9"])
    }

    @Test func escapesInstructionsAsTOML() {
        #expect(CodexClient.tomlString("a \"b\" \\ c/d\nnext\ttab") == "\"a \\\"b\\\" \\\\ c/d\\nnext\\ttab\"")
        #expect(CodexClient.tomlString("é ✓") == "\"é ✓\"")
    }

    @Test func carriesEarlierTurnsOnlyWhenCodexHasNoThread() throws {
        let messages = [
            AgentRequestMessage(role: .user, content: [.content(.text("first"))]),
            AgentRequestMessage(role: .assistant, content: [.content(.text("reply"))]),
            AgentRequestMessage(role: .user, content: [.content(.text("second"))]),
        ]
        #expect(try CodexClient.prompt(messages: messages, includeHistory: false) == "second")
        let withHistory = try CodexClient.prompt(messages: messages, includeHistory: true)
        #expect(withHistory.contains("User: first"))
        #expect(withHistory.hasSuffix("second"))
    }

    @Test func codexModelsNeedASignInNotAnAPIKey() {
        #expect(AgentModel.codexSol.provider == .codex)
        #expect(AgentModel.codexSol.codexModelID == "gpt-6.2-sol")
        #expect(!AgentProvider.apiKeyProviders.contains(.codex))
        let route = AgentRouting.route(
            model: .codexSol, credentials: AgentCredentialSnapshot(), hasHostedCredits: false, hasPaidPlan: false
        )
        #expect(route == .unavailable)
        let signedIn = AgentRouting.route(
            model: .codexSol, credentials: AgentCredentialSnapshot(signedInSubscriptions: [.codex]),
            hasHostedCredits: false, hasPaidPlan: false
        )
        #expect(signedIn == .codex)
    }
}
