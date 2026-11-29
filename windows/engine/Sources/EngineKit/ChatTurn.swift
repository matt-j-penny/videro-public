import Foundation
import VideroCore

/// One chat turn: what the app asks Claude Code, and how to reach Videro's MCP server.
public struct ChatTurnRequest: Decodable, Sendable {
    public struct Message: Decodable, Sendable {
        public var role: String
        public var text: String
    }

    public var claudePath: String
    public var workingDirectory: String
    public var mcpURL: String
    public var modelAlias: String
    public var resumeId: String?
    public var history: [Message]
    public var text: String
    public var skillDirectories: [String]
    /// Templates attached to the draft; only those whose @token is still in the text are sent.
    public var templateMentions: [AgentMotionTemplateMention]?
}

/// Lines a chat turn reports back, one JSON object each.
public enum ChatTurnEvent: Encodable, Equatable, Sendable {
    /// Claude Code is running as this process, so the app can stop it.
    case started(pid: Int32)
    case text(String)
    case done(sessionId: String?, modelId: String?)
    case failed(message: String, signedOut: Bool)

    private enum CodingKeys: String, CodingKey { case type, pid, text, sessionId, modelId, message, signedOut }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .started(let pid):
            try c.encode("started", forKey: .type)
            try c.encode(pid, forKey: .pid)
        case .text(let text):
            try c.encode("text", forKey: .type)
            try c.encode(text, forKey: .text)
        case .done(let sessionId, let modelId):
            try c.encode("done", forKey: .type)
            try c.encodeIfPresent(sessionId, forKey: .sessionId)
            try c.encodeIfPresent(modelId, forKey: .modelId)
        case .failed(let message, let signedOut):
            try c.encode("failed", forKey: .type)
            try c.encode(message, forKey: .message)
            try c.encode(signedOut, forKey: .signedOut)
        }
    }
}

public enum ChatTurn {
    /// What MCP clients are told about Videro: the Mac's instructions, and what Windows can't do yet.
    public static let instructions = AgentInstructions.serverInstructions + AgentInstructions.skillDiscovery + windowsNote

    private static let windowsNote = """


        # Videro for Windows
        This is Videro for Windows. Only the tools in your tool list are available here; where these \
        instructions name a tool you don't have, say that it isn't available on Windows yet instead of \
        working around it. Tools act on the timeline and playhead the user has in front of them.
        """

    static func system(skillDirectories: [URL]) -> String {
        AgentInstructions.serverInstructions + windowsNote + AgentInstructions.skillsSection(SkillTools.index(SkillTools.scan(skillDirectories).map(\.skill)))
    }

    /// The stream-json line Claude Code reads, carrying earlier messages when there's no session to resume.
    public static func input(_ request: ChatTurnRequest) throws -> Data {
        var content: [[String: Any]] = []
        if request.resumeId == nil, let history = ClaudeCode.historyBlock(request.history.map { ($0.role == "user", $0.text) }) {
            content.append(history)
        }
        let templates = (request.templateMentions ?? []).filter { MentionContext.isReferenced($0.displayName, in: request.text) }
        if !templates.isEmpty {
            let hint = MentionContext.hint(
                entries: templates.map(MentionContext.entry(for:)),
                notes: MentionContext.notes(referencesClips: false, referencesRanges: false, referencesTemplates: true)
            )
            content.append(["type": "text", "text": hint])
        }
        content.append(["type": "text", "text": request.text])
        return try ClaudeCode.userLine(content: content)
    }

    /// Runs Claude Code to the end of the turn, reporting each event as it happens.
    public static func run(_ request: ChatTurnRequest, emit: (ChatTurnEvent) -> Void) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: request.claudePath)
        process.arguments = ClaudeCode.arguments(
            system: system(skillDirectories: request.skillDirectories.map { URL(fileURLWithPath: $0, isDirectory: true) }), modelAlias: request.modelAlias, effort: nil, resumeID: request.resumeId, mcpURL: request.mcpURL
        )
        process.currentDirectoryURL = URL(fileURLWithPath: request.workingDirectory, isDirectory: true)
        process.environment = ClaudeCode.environment(ProcessInfo.processInfo.environment)
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        do {
            try process.run()
            emit(.started(pid: process.processIdentifier))
            try stdin.fileHandleForWriting.write(contentsOf: try input(request))
            try stdin.fileHandleForWriting.close()
        } catch {
            emit(.failed(message: "Couldn't start Claude Code: \(error.localizedDescription)", signedOut: false))
            return
        }

        var parser = ClaudeCodeStreamParser()
        var buffer = Data()
        let reader = stdout.fileHandleForReading
        while let chunk = try? reader.read(upToCount: 65_536), !chunk.isEmpty {
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex...newline)
                for text in parser.consume(line: line) { emit(.text(text)) }
            }
        }
        process.waitUntilExit()

        if let failure = parser.failure {
            emit(.failed(message: String(failure.prefix(600)), signedOut: ClaudeCode.isSignedOut(failure)))
        } else if !parser.sawResult {
            let detail = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let message = detail.isEmpty ? "Claude Code stopped without replying (exit \(process.terminationStatus))." : detail
            emit(.failed(message: String(message.prefix(600)), signedOut: ClaudeCode.isSignedOut(message)))
        } else {
            emit(.done(sessionId: parser.sessionID, modelId: parser.modelID))
        }
    }
}
