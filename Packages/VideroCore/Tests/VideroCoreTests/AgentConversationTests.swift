import Foundation
import Testing
@testable import VideroCore

@Suite("Agent conversation")
struct AgentConversationTests {
    @Test func orphanedToolCallsGetErrorResultsBeforeTheNextTurn() throws {
        var messages = [
            AgentMessage(role: .user, blocks: [.text("Cut it")]),
            AgentMessage(role: .assistant, blocks: [.toolUse(id: "a", name: "get_timeline", inputJSON: "{}"), .toolUse(id: "b", name: "split_clips", inputJSON: "{}")]),
            AgentMessage(role: .user, blocks: [.toolResult(toolUseId: "a", content: [.text("ok")], isError: false)]),
            AgentMessage(role: .assistant, blocks: [.toolUse(id: "c", name: "undo", inputJSON: "{}")]),
        ]
        AgentConversation.resolveOrphanToolUses(in: &messages)
        #expect(messages.count == 5)
        guard case .toolResult("b", _, true) = messages[2].blocks[0] else { Issue.record("b unresolved"); return }
        guard case .toolResult("c", _, true) = messages[4].blocks[0] else { Issue.record("c unresolved"); return }
    }

    @Test func pendingToolUsesSkipCallsThatHaveResults() {
        let assistant = AgentMessage(role: .assistant, blocks: [
            .text("Reading"),
            .toolUse(id: "a", name: "get_timeline", inputJSON: "{}"),
            .toolUse(id: "b", name: "get_media", inputJSON: "{\"x\":1}"),
        ])
        let messages = [assistant, AgentMessage(role: .user, blocks: [.toolResult(toolUseId: "a", content: [], isError: false)])]
        #expect(AgentConversation.pendingToolUses(ofAssistant: assistant.id, in: messages).map(\.id) == ["b"])
    }

    @Test func incompleteBlocksAndEmptyTurnsAreDropped() {
        let partial = AgentMessage(role: .assistant, blocks: [.thinking(text: "hm", signature: ""), .text("")])
        var messages = [AgentMessage(role: .user, blocks: [.text("Hi")]), partial]
        AgentConversation.dropIncompleteBlocks(ofAssistant: partial.id, in: &messages)
        #expect(messages.count == 1)
    }

    @Test func requestMessagesSkipNoticesAndPrefixUserContext() {
        let user = AgentMessage(role: .user, blocks: [.text("Trim @clip")])
        let request = AgentConversation.requestMessages([
            AgentMessage(role: .system, blocks: [.text("Notice")]),
            user,
            AgentMessage(role: .assistant, blocks: [.text("Done")]),
        ]) { $0.id == user.id ? [.content(.text("context"))] : [] }
        #expect(request.map(\.role) == [.user, .assistant])
        #expect(request[0].text == "context\nTrim @clip")
    }

    @Test func anthropicStreamAssemblesToolCallsFromJSONDeltas() throws {
        var parser = AgentStreamParser(provider: .anthropic)
        let lines = [
            #"data: {"type":"message_start","message":{"usage":{"input_tokens":3}}}"#,
            #"data: {"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"t1","name":"get_timeline"}}"#,
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\"a\":"}}"#,
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"1}"}}"#,
            #"data: {"type":"content_block_stop","index":0}"#,
            #"data: {"type":"message_delta","delta":{"stop_reason":"tool_use"}}"#,
        ]
        let events = try lines.flatMap { try parser.consume(line: $0) }
        #expect(events == [.toolUseComplete(id: "t1", name: "get_timeline", inputJSON: "{\"a\":1}"), .messageStop(stopReason: .toolUse)])
        #expect(parser.usage?["input_tokens"] as? Int == 3)
    }

    @Test func openAIStreamWithoutATerminalEventFails() throws {
        var parser = AgentStreamParser(provider: .openAI)
        _ = try parser.consume(line: #"data: {"type":"response.output_text.delta","delta":"Hi"}"#)
        #expect(throws: AgentClientTransportError.self) { try parser.finish() }
    }
}
