import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import EngineKit
import VideroCore

@Suite("API-key agent turns")
struct AgentTurnTests {
    /// Answers each request with the next canned stream and records what was sent.
    final class Provider: @unchecked Sendable {
        private let lock = NSLock()
        private var replies: [[String]]
        private(set) var bodies: [[String: Any]] = []

        init(_ replies: [[String]]) { self.replies = replies }

        func stream(_ request: URLRequest) -> AsyncThrowingStream<String, Error> {
            lock.lock()
            defer { lock.unlock() }
            bodies.append((try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any] ?? [:])
            let lines = replies.isEmpty ? [] : replies.removeFirst()
            return AsyncThrowingStream { continuation in
                lines.forEach { continuation.yield($0) }
                continuation.finish()
            }
        }
    }

    private func request(_ messages: [AgentMessage]) -> AgentTurnRequest {
        AgentTurnRequest(model: "claude-sonnet-5", effort: "medium", apiKey: "test", endpoint: nil, messages: messages, skillDirectories: [])
    }

    @Test func toolCallsRunThroughTheAppAndTheLoopContinues() async throws {
        let provider = Provider([
            [
                #"data: {"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"t1","name":"get_timeline"}}"#,
                #"data: {"type":"content_block_stop","index":0}"#,
                #"data: {"type":"message_delta","delta":{"stop_reason":"tool_use"}}"#,
            ],
            [
                #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Done."}}"#,
                #"data: {"type":"message_delta","delta":{"stop_reason":"end_turn"}}"#,
            ],
        ])
        var events: [AgentTurnEvent] = []
        var calls: [String] = []
        await AgentTurn.run(request([AgentMessage(role: .user, blocks: [.text("Read it")])]), stream: provider.stream, runTool: { _, name, _ in
            calls.append(name)
            return AgentTurnToolReply(text: "{\"tracks\":[]}", isError: false, images: [ImageBlock(base64: "aGk=", mediaType: "image/png")])
        }, emit: { events.append($0) })

        #expect(calls == ["get_timeline"])
        guard case .done = events.last else { Issue.record("turn did not finish: \(events)"); return }
        let messages = events.compactMap { event -> AgentMessage? in
            if case .message(let message) = event { return message }
            return nil
        }
        #expect(messages.map(\.role) == [.assistant, .user, .assistant])
        let second = try #require(provider.bodies.last?["messages"] as? [[String: Any]])
        let toolResult = try #require((second[2]["content"] as? [[String: Any]])?.first)
        #expect(toolResult["type"] as? String == "tool_result")
        #expect((toolResult["content"] as? [[String: Any]])?.map { $0["type"] as? String } == ["text", "image"])
    }

    @Test func providerErrorsEndTheTurnWithTheMacsMessage() async {
        let failing: @Sendable (URLRequest) -> AsyncThrowingStream<String, Error> = { _ in
            AsyncThrowingStream { $0.finish(throwing: HTTPStatusError(status: 401, body: "invalid x-api-key")) }
        }
        var events: [AgentTurnEvent] = []
        await AgentTurn.run(request([AgentMessage(role: .user, blocks: [.text("Hi")])]), stream: failing, runTool: { _, _, _ in nil }, emit: { events.append($0) })
        guard case .failed(let message) = events.last else { Issue.record("expected failure"); return }
        #expect(message == "Anthropic API error (401): invalid x-api-key")
    }

    @Test func unknownModelsAndEffortsAreRefusedBeforeAnyRequest() async {
        let provider = Provider([])
        var events: [AgentTurnEvent] = []
        var bad = request([AgentMessage(role: .user, blocks: [.text("Hi")])])
        bad.effort = "minimal"
        await AgentTurn.run(bad, stream: provider.stream, runTool: { _, _, _ in nil }, emit: { events.append($0) })
        guard case .failed = events.last else { Issue.record("expected refusal"); return }
        #expect(provider.bodies.isEmpty)
    }
}
