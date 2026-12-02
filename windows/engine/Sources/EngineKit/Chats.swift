import Foundation
import VideroCore

/// A saved chat as the Windows agent panel shows it, newest chats first. Messages are the Mac's, tool calls included.
public struct ChatSummary: Encodable, Sendable {
    public var id: String
    public var title: String
    /// Milliseconds since 1970, as JavaScript dates take it.
    public var updatedAt: Double
    public var messages: [AgentMessage]
}

/// Chats live in the project package as chat/<id>.json in the Mac's format, so either app opens them.
extension Engine {
    private var chatDirectory: URL? {
        projectURL?.appendingPathComponent(ChatSessionStore.dirName, isDirectory: true)
    }

    func chats() throws -> [ChatSummary] {
        guard projectURL != nil else { throw EngineError(code: "no_project", message: "Open a project first") }
        return ChatSessionStore.load(from: projectURL)
            .filter { !$0.messages.isEmpty }
            .sorted { $0.updatedAt > $1.updatedAt }
            .map { session in
                ChatSummary(
                    id: session.id.uuidString,
                    title: session.title,
                    updatedAt: session.updatedAt.timeIntervalSince1970 * 1000,
                    messages: session.messages
                )
            }
    }

    /// Adds messages to a chat, keeping what it already holds; a message already saved is not added twice.
    func appendChat(id: String, messages added: [AgentMessage]) throws {
        guard let uuid = UUID(uuidString: id) else {
            throw EngineError(code: "invalid_request", message: "appendChat requires a chat id")
        }
        var session = ChatSessionStore.load(from: projectURL).first { $0.id == uuid }
            ?? ChatSession(id: uuid, isOpen: false)
        let known = Set(session.messages.map(\.id))
        let new = added.filter { !known.contains($0.id) }
        guard !new.isEmpty else { return }
        session.messages += new
        session.updatedAt = Date()
        if session.title == ChatSession.untitled, let first = session.messages.first(where: { $0.role == .user }) {
            session.title = ChatSession.title(from: first)
        }
        try write(session)
    }

    private func write(_ session: ChatSession) throws {
        guard let directory = chatDirectory else { throw EngineError(code: "no_project", message: "Open a project first") }
        guard let data = ChatSessionStore.encodeSession(session) else {
            throw EngineError(code: "chat_unsaved", message: "Chat \(session.id.uuidString) could not be encoded")
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appendingPathComponent("\(session.id.uuidString).json"), options: .atomic)
        } catch {
            throw EngineError(code: "chat_unsaved", message: "Chat \(session.id.uuidString) could not be saved: \(error.localizedDescription)")
        }
    }

    func deleteChat(id: String) throws {
        guard let directory = chatDirectory, let uuid = UUID(uuidString: id) else {
            throw EngineError(code: "invalid_request", message: "deleteChat requires an open project and a chat id")
        }
        let file = directory.appendingPathComponent("\(uuid.uuidString).json")
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            try FileManager.default.removeItem(at: file)
        } catch {
            throw EngineError(code: "chat_undeleted", message: "Chat \(id) could not be deleted: \(error.localizedDescription)")
        }
    }
}
