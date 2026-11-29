import Foundation
import Testing
@testable import EngineKit
import VideroCore

@Suite("Engine saved chats")
struct ChatStoreTests {
    private func project() throws -> (URL, Engine) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("chats-\(UUID().uuidString).videro", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let timeline = Timeline(name: "Main", tracks: [])
        try JSONEncoder().encode(ProjectFile(timelines: [timeline], activeTimelineId: timeline.id))
            .write(to: url.appendingPathComponent(ProjectPackage.timelineFilename))
        var engine = Engine()
        _ = engine.handle(line: #"{"id":1,"command":"open","path":"\#(url.path)"}"#)
        return (url, engine)
    }

    @Test func appendedChatsListNewestFirstWithTheirTitle() throws {
        var (url, engine) = try project()
        defer { try? FileManager.default.removeItem(at: url) }
        let id = UUID().uuidString
        let saved = engine.handle(line: #"{"id":2,"command":"appendChat","chatId":"\#(id)","messages":[{"role":"user","text":"Cut the ums please"},{"role":"assistant","text":"Done."}]}"#)
        #expect(saved.ok)
        let chats = try #require(engine.handle(line: #"{"id":3,"command":"listChats"}"#).chats)
        #expect(chats.map(\.title) == ["Cut the ums please"])
        #expect(chats[0].messages.map(\.text) == ["Cut the ums please", "Done."])
        #expect(ChatSessionStore.load(from: url).first?.messages.count == 2)
    }

    @Test func appendingKeepsAMacChatsToolCalls() throws {
        var (url, engine) = try project()
        defer { try? FileManager.default.removeItem(at: url) }
        let mac = ChatSession(title: "Mac chat", messages: [
            AgentMessage(role: .user, blocks: [.text("Trim it")]),
            AgentMessage(role: .assistant, blocks: [.toolUse(id: "t1", name: "get_timeline", inputJSON: "{}"), .text("Trimmed.")]),
        ])
        let dir = url.appendingPathComponent(ChatSessionStore.dirName, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try #require(ChatSessionStore.encodeSession(mac)).write(to: dir.appendingPathComponent("\(mac.id.uuidString).json"))

        _ = engine.handle(line: #"{"id":2,"command":"appendChat","chatId":"\#(mac.id.uuidString)","messages":[{"role":"user","text":"Thanks"}]}"#)
        let reloaded = try #require(ChatSessionStore.load(from: url).first)
        #expect(reloaded.title == "Mac chat" && reloaded.messages.count == 3)
        guard case .toolUse = reloaded.messages[1].blocks[0] else { Issue.record("tool call dropped"); return }

        _ = engine.handle(line: #"{"id":3,"command":"deleteChat","chatId":"\#(mac.id.uuidString)"}"#)
        #expect(ChatSessionStore.load(from: url).isEmpty)
    }
}
