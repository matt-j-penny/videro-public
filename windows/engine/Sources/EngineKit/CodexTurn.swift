import Foundation
import VideroCore

/// One chat turn through Codex on the user's ChatGPT subscription; Codex edits through Videro's MCP server.
public struct CodexTurnRequest: Decodable, Sendable {
    public var codexPath: String
    public var workingDirectory: String
    public var mcpURL: String
    public var model: String
    public var effort: String
    public var threadId: String?
    public var history: [ChatTurnRequest.Message]
    /// The new message, with its mention context ahead of it.
    public var text: String
    public var skillDirectories: [String]
    public var imagePaths: [String]?
}

public enum CodexTurn {
    /// Runs Codex to the end of the turn; `done` carries Codex's thread so the next message resumes it.
    public static func run(_ request: CodexTurnRequest, emit: (ChatTurnEvent) -> Void) {
        guard let model = AgentModel(rawValue: request.model), model.provider == .codex,
              let effort = AgentReasoningEffort(rawValue: request.effort) else {
            return emit(.failed(message: "\(request.model) isn't a Codex model.", signedOut: false))
        }
        let messages = request.history.map {
            AgentRequestMessage(role: $0.role == "user" ? .user : .assistant, content: [.content(.text($0.text))])
        } + [AgentRequestMessage(role: .user, content: [.content(.text(request.text))])]
        guard let prompt = Codex.prompt(messages: messages, includeHistory: request.threadId == nil) else {
            return emit(.failed(message: "The agent request has no user message.", signedOut: false))
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: request.codexPath)
        process.arguments = Codex.arguments(
            system: ChatTurn.system(skillDirectories: request.skillDirectories.map { URL(fileURLWithPath: $0, isDirectory: true) }),
            settings: AgentRunSettings(model: model, reasoningEffort: effort),
            threadID: request.threadId,
            imagePaths: request.imagePaths ?? [],
            mcpURL: request.mcpURL
        )
        process.currentDirectoryURL = URL(fileURLWithPath: request.workingDirectory, isDirectory: true)
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        do {
            try process.run()
            emit(.started(pid: process.processIdentifier))
            try stdin.fileHandleForWriting.write(contentsOf: Data(prompt.utf8))
            try stdin.fileHandleForWriting.close()
        } catch {
            return emit(.failed(message: "Couldn't start Codex: \(error.localizedDescription)", signedOut: false))
        }

        var parser = CodexStreamParser()
        var buffer = Data()
        let reader = stdout.fileHandleForReading
        while let chunk = try? reader.read(upToCount: 65_536), !chunk.isEmpty {
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex...newline)
                for case .textDelta(let text) in parser.consume(line: line) { emit(.text(text)) }
            }
        }
        process.waitUntilExit()

        if let failure = parser.failure {
            emit(.failed(message: String(failure.prefix(600)), signedOut: Codex.isSignedOut(failure)))
        } else if !parser.sawTurnEnd {
            let detail = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let message = detail.isEmpty ? "Codex stopped without replying (exit \(process.terminationStatus))." : detail
            emit(.failed(message: String(message.prefix(600)), signedOut: Codex.isSignedOut(message)))
        } else {
            emit(.done(sessionId: parser.threadID, modelId: nil))
        }
    }
}
