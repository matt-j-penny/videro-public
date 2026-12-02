import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import VideroCore

/// One API-key chat turn: the conversation so far, ending with the user's new message, and how to reach the provider.
public struct AgentTurnRequest: Decodable, Sendable {
    public var model: String
    public var effort: String
    public var apiKey: String
    /// Replaces the provider's endpoint, for a local test server.
    public var endpoint: String?
    public var messages: [AgentMessage]
    public var skillDirectories: [String]
    /// The editing profile's instructions, added to the system prompt as on the Mac.
    public var profileInstructions: String?
    /// Images inlined ahead of a user message's text, keyed by message id: mentioned stills.
    public var images: [String: [ImageBlock]]?
}

public struct ImageBlock: Codable, Sendable, Equatable {
    public var base64: String
    public var mediaType: String
}

/// A tool's answer as the app sends it back to the turn.
public struct AgentTurnToolReply: Decodable, Sendable {
    public var text: String
    public var isError: Bool
    public var images: [ImageBlock]?
}

/// Lines an API-key turn reports, one JSON object each.
public enum AgentTurnEvent: Encodable, Sendable {
    /// The assistant message being streamed, as it stands now.
    case blocks(messageId: UUID, blocks: [AgentContentBlock])
    /// A finished message to keep: the assistant's, or the tool results that answer it.
    case message(AgentMessage)
    /// Asks the app to run a tool; it answers with one `AgentTurnToolReply` line.
    case toolCall(id: String, name: String, arguments: String)
    case done
    case failed(message: String)

    private enum CodingKeys: String, CodingKey { case type, messageId, blocks, message, id, name, arguments }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .blocks(let messageId, let blocks):
            try c.encode("blocks", forKey: .type)
            try c.encode(messageId, forKey: .messageId)
            try c.encode(blocks, forKey: .blocks)
        case .message(let message):
            try c.encode("message", forKey: .type)
            try c.encode(message, forKey: .message)
        case .toolCall(let id, let name, let arguments):
            try c.encode("toolCall", forKey: .type)
            try c.encode(id, forKey: .id)
            try c.encode(name, forKey: .name)
            try c.encode(arguments, forKey: .arguments)
        case .done:
            try c.encode("done", forKey: .type)
        case .failed(let message):
            try c.encode("failed", forKey: .type)
            try c.encode(message, forKey: .message)
        }
    }
}

public enum AgentTurn {
    /// Streamed blocks are reported at most this often, as the Mac's chat redraws.
    static let snapshotInterval: Duration = .milliseconds(50)

    /// Runs the tool loop to the end of the turn. `runTool` hands a call to the app and waits for its answer.
    public static func run(
        _ request: AgentTurnRequest,
        stream: @escaping @Sendable (URLRequest) -> AsyncThrowingStream<String, Error> = SSELines.stream,
        runTool: (String, String, String) -> AgentTurnToolReply?,
        emit: (AgentTurnEvent) -> Void
    ) async {
        guard let model = AgentModel(rawValue: request.model), AgentProvider.apiKeyProviders.contains(model.provider) else {
            return emit(.failed(message: "\(request.model) isn't a model Videro reaches with an API key."))
        }
        guard let effort = AgentReasoningEffort(rawValue: request.effort), model.supportedReasoningEfforts.contains(effort) else {
            return emit(.failed(message: "\(request.effort) isn't a reasoning effort \(model.rawValue) supports."))
        }
        guard !request.apiKey.isEmpty else {
            return emit(.failed(message: AgentClientTransportError.missingAPIKey(model.provider).localizedDescription))
        }
        guard let url = (request.endpoint ?? model.provider.endpoint).flatMap(URL.init(string:)) else {
            return emit(.failed(message: "The \(model.provider.displayName) address is invalid."))
        }
        let settings = AgentRunSettings(model: model, reasoningEffort: effort)
        let system = ChatTurn.system(skillDirectories: request.skillDirectories.map { URL(fileURLWithPath: $0, isDirectory: true) })
            + (request.profileInstructions.map { "\n\n" + $0 } ?? "")
        let tools = SharedToolDefinitions.all.map {
            AgentToolSchema(name: $0.name.rawValue, description: $0.description, inputSchema: $0.inputSchema)
        }
        var messages = request.messages
        AgentConversation.resolveOrphanToolUses(in: &messages)

        while true {
            let requestMessages = AgentConversation.requestMessages(messages) { message in
                let images = (request.images?[message.id.uuidString] ?? []).map { AgentRequestBlock.image(base64: $0.base64, mediaType: $0.mediaType) }
                return (message.contextHint.map { [AgentRequestBlock.content(.text($0))] } ?? []) + images
            }
            var http = URLRequest(url: url)
            http.httpMethod = "POST"
            http.timeoutInterval = 600
            for (field, value) in model.provider.headers(apiKey: request.apiKey) { http.setValue(value, forHTTPHeaderField: field) }
            do {
                http.httpBody = try JSONSerialization.data(
                    withJSONObject: settings.requestBody(system: system, tools: tools, messages: requestMessages),
                    options: [.sortedKeys]
                )
            } catch {
                return emit(.failed(message: "The request couldn't be encoded: \(error.localizedDescription)"))
            }

            let assistant = AgentMessage(role: .assistant, blocks: [])
            var reducer = AgentStreamReducer(model: model)
            var parser = AgentStreamParser(provider: model.provider)
            let clock = ContinuousClock()
            var lastSnapshot = clock.now
            do {
                for try await line in stream(http) {
                    for event in try parser.consume(line: line) where reducer.apply(event) {
                        if clock.now - lastSnapshot >= snapshotInterval {
                            lastSnapshot = clock.now
                            emit(.blocks(messageId: assistant.id, blocks: reducer.blocks))
                        }
                    }
                }
                try parser.finish()
            } catch {
                messages.append(AgentMessage(id: assistant.id, role: .assistant, blocks: reducer.blocks))
                AgentConversation.dropIncompleteBlocks(ofAssistant: assistant.id, in: &messages)
                if let kept = messages.last, kept.id == assistant.id { emit(.message(kept)) }
                if let status = error as? HTTPStatusError {
                    return emit(.failed(message: AgentClientTransportError.httpError(provider: model.provider, status: status.status, body: status.body).localizedDescription))
                }
                return emit(.failed(message: error.localizedDescription))
            }

            messages.append(AgentMessage(id: assistant.id, role: .assistant, blocks: reducer.blocks))
            AgentConversation.dropIncompleteBlocks(ofAssistant: assistant.id, in: &messages)
            if let kept = messages.last, kept.id == assistant.id { emit(.message(kept)) }

            switch reducer.stopReason {
            case .refusal:
                return emit(.failed(message: "The selected model refused this request. Revise the prompt and try again."))
            case .toolUse:
                var results: [AgentContentBlock] = []
                for use in AgentConversation.pendingToolUses(ofAssistant: assistant.id, in: messages) {
                    emit(.toolCall(id: use.id, name: use.name, arguments: use.inputJSON))
                    guard let reply = runTool(use.id, use.name, use.inputJSON) else {
                        results.append(.toolResult(toolUseId: use.id, content: [.text("Cancelled")], isError: true))
                        continue
                    }
                    let images = (reply.images ?? []).map { ToolResult.Block.image(base64: $0.base64, mediaType: $0.mediaType) }
                    results.append(.toolResult(toolUseId: use.id, content: [.text(reply.text)] + images, isError: reply.isError))
                }
                let answer = AgentMessage(role: .user, blocks: results)
                messages.append(answer)
                emit(.message(answer))
            default:
                return emit(.done)
            }
        }
    }
}

/// A streaming HTTP response as text lines, through URLSession on every platform.
public enum SSELines {
    @Sendable public static func stream(_ request: URLRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let delegate = Delegate(continuation: continuation)
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 1
            let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: queue)
            let task = session.dataTask(with: request)
            continuation.onTermination = { _ in
                task.cancel()
                session.invalidateAndCancel()
            }
            task.resume()
        }
    }

    /// Delegate callbacks run one at a time on the session's serial queue, which owns `buffer` and `status`.
    private final class Delegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let continuation: AsyncThrowingStream<String, Error>.Continuation
        var buffer = Data()
        var status = 200

        init(continuation: AsyncThrowingStream<String, Error>.Continuation) {
            self.continuation = continuation
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            status = (response as? HTTPURLResponse)?.statusCode ?? 200
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            buffer.append(data)
            guard status < 400 else { return }
            while let newline = buffer.firstIndex(of: 0x0A) {
                var line = buffer[buffer.startIndex..<newline]
                if line.last == 0x0D { line = line.dropLast() }
                continuation.yield(String(decoding: line, as: UTF8.self))
                buffer.removeSubrange(buffer.startIndex...newline)
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            defer { session.finishTasksAndInvalidate() }
            if let error { return continuation.finish(throwing: error) }
            let rest = String(decoding: buffer, as: UTF8.self)
            if status >= 400 {
                return continuation.finish(throwing: HTTPStatusError(status: status, body: rest))
            }
            if !rest.isEmpty { continuation.yield(rest) }
            continuation.finish()
        }
    }
}

public struct HTTPStatusError: Error {
    public var status: Int
    public var body: String
}
