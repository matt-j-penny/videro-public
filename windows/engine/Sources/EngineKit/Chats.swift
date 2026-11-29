import Foundation
import VideroCore

/// A saved chat as the Windows agent panel shows it: its text messages, newest chats first.
public struct ChatSummary: Codable, Sendable, Equatable {
    public struct Message: Codable, Sendable, Equatable {
        public var role: String
        public var text: String
    }

    public var id: String
    public var title: String
    /// Milliseconds since 1970, as JavaScript dates take it.
    public var updatedAt: Double
    public var messages: [Message]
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
                    messages: session.messages.compactMap { message in
                        guard message.role != .system else { return nil }
                        let text = message.blocks.compactMap { block -> String? in
                            if case .text(let text) = block { return text }
                            return nil
                        }.joined(separator: "\n\n")
                        return text.isEmpty ? nil : ChatSummary.Message(role: message.role.rawValue, text: text)
                    }
                )
            }
    }

    /// Adds messages to a chat, keeping what it already holds (a Mac chat's tool calls included).
    func appendChat(id: String, messages: [ChatSummary.Message]) throws {
        guard let directory = chatDirectory, let uuid = UUID(uuidString: id) else {
            throw EngineError(code: "invalid_request", message: "appendChat requires an open project and a chat id")
        }
        let added = try messages.map { message -> AgentMessage in
            guard let role = AgentMessage.Role(rawValue: message.role), role != .system else {
                throw EngineError(code: "invalid_request", message: "Chat messages are from user or assistant")
            }
            return AgentMessage(role: role, blocks: [.text(message.text)])
        }
        guard !added.isEmpty else { return }
        var session = ChatSessionStore.load(from: projectURL).first { $0.id == uuid }
            ?? ChatSession(id: uuid, isOpen: false)
        session.messages += added
        session.updatedAt = Date()
        if session.title == ChatSession.untitled, let first = session.messages.first(where: { $0.role == .user }) {
            session.title = ChatSession.title(from: first)
        }
        guard let data = ChatSessionStore.encodeSession(session) else {
            throw EngineError(code: "chat_unsaved", message: "Chat \(id) could not be encoded")
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appendingPathComponent("\(session.id.uuidString).json"), options: .atomic)
        } catch {
            throw EngineError(code: "chat_unsaved", message: "Chat \(id) could not be saved: \(error.localizedDescription)")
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
