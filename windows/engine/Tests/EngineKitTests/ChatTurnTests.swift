import Foundation
import Testing
@testable import EngineKit
import VideroCore

@Suite("Engine chat turn")
struct ChatTurnTests {
    private func request(claudePath: String = "/bin/false", resumeId: String? = nil, directory: String = NSTemporaryDirectory()) -> ChatTurnRequest {
        ChatTurnRequest(
            claudePath: claudePath, workingDirectory: directory, mcpURL: "http://127.0.0.1:19789/mcp", modelAlias: "sonnet",
            resumeId: resumeId, history: [.init(role: "user", text: "Hi"), .init(role: "assistant", text: "Hello")], text: "Cut the ums",
            skillDirectories: []
        )
    }

    private func content(_ data: Data) throws -> [[String: Any]] {
        let line = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require((line["message"] as? [String: Any])?["content"] as? [[String: Any]])
    }

    @Test func newChatCarriesEarlierMessages() throws {
        let blocks = try content(ChatTurn.input(request()))
        #expect(blocks.count == 2)
        #expect((blocks[0]["text"] as? String)?.contains("User: Hi\n\nAssistant: Hello") == true)
        #expect(blocks[1]["text"] as? String == "Cut the ums")
    }

    @Test func resumedChatSendsOnlyTheNewMessage() throws {
        let blocks = try content(ChatTurn.input(request(resumeId: "s1")))
        #expect(blocks.map { $0["text"] as? String } == ["Cut the ums"])
    }

    @Test func systemPromptListsInstalledSkills() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("skills-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("rough-cut"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try "---\nname: Rough cut\ndescription: Cut a talking head\n---\nSteps".write(
            to: directory.appendingPathComponent("rough-cut/SKILL.md"), atomically: true, encoding: .utf8)
        let system = ChatTurn.system(skillDirectories: [directory])
        #expect(system.contains("- rough-cut: Cut a talking head"))
        #expect(system.contains("Videro for Windows"))
    }

    @Test func referencedTemplatesSendTheSharedMentionContext() throws {
        var turn = request(resumeId: "s1")
        turn.text = "Use @lower-third for the intro"
        turn.templateMentions = [
            AgentMotionTemplateMention(id: "lower-third", name: "Lower Third", htmlPath: "/T/lower-third.html"),
            AgentMotionTemplateMention(id: "removed", name: "Removed", htmlPath: "/T/removed.html"),
        ]
        let blocks = try content(ChatTurn.input(turn))
        let expected = MentionContext.hint(
            entries: [MentionContext.entry(for: turn.templateMentions![0])],
            notes: MentionContext.notes(referencesClips: false, referencesRanges: false, referencesTemplates: true)
        )
        #expect(blocks.map { $0["text"] as? String } == [expected, "Use @lower-third for the intro"])
    }

    #if !os(Windows)
    @Test func streamsTextThenFinishesWithTheSession() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("chat-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let script = directory.appendingPathComponent("claude")
        try """
        #!/bin/sh
        cat > /dev/null
        echo '{"type":"system","subtype":"init","session_id":"s9","model":"claude-sonnet-5"}'
        echo '{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"Done."}}}'
        echo '{"type":"result","subtype":"success","is_error":false,"result":"Done.","session_id":"s9"}'
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        var events: [ChatTurnEvent] = []
        ChatTurn.run(request(claudePath: script.path, directory: directory.path)) { events.append($0) }
        guard case .started = events.first else { Issue.record("expected a start, got \(events)"); return }
        #expect(Array(events.dropFirst()) == [.text("Done."), .done(sessionId: "s9", modelId: "claude-sonnet-5")])
    }

    @Test func reportsAClaudeCodeThatStopsWithoutReplying() {
        var events: [ChatTurnEvent] = []
        ChatTurn.run(request(claudePath: "/usr/bin/false")) { events.append($0) }
        guard case .failed = events.last else { Issue.record("expected a failure, got \(events)"); return }
    }
    #endif
}
