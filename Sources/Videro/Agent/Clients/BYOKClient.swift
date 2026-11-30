import Foundation

struct BYOKClient: AgentClient {
    let apiKey: String
    let settings: AgentRunSettings

    func stream(
        system: String,
        tools: [AgentToolSchema],
        messages: [AgentRequestMessage],
        context: AgentRequestContext
    ) -> AsyncThrowingStream<AgentStreamEvent, Error> {
        makeAgentStream { continuation in
            try await run(
                system: system,
                tools: tools,
                messages: messages,
                continuation: continuation
            )
        }
    }

    private func run(
        system: String,
        tools: [AgentToolSchema],
        messages: [AgentRequestMessage],
        continuation: AsyncThrowingStream<AgentStreamEvent, Error>.Continuation
    ) async throws {
        let provider = settings.model.provider
        guard !apiKey.isEmpty else { throw AgentClientTransportError.missingAPIKey(provider) }

        // Subscription providers run through their own tools, with no API key.
        guard let endpoint = provider.endpoint.flatMap(URL.init(string:)) else {
            throw AgentClientTransportError.missingAPIKey(provider)
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        for (field, value) in provider.headers(apiKey: apiKey) {
            request.setValue(value, forHTTPHeaderField: field)
        }
        request.httpBody = try JSONSerialization.data(
            withJSONObject: settings.requestBody(system: system, tools: tools, messages: messages),
            options: [.sortedKeys]
        )

        let bytes = try await AgentHTTP.bytes(for: request) { status, body in
            AgentClientTransportError.httpError(provider: provider, status: status, body: body)
        }
        try await provider.parseSSE(bytes: bytes, continuation: continuation)
    }
}
