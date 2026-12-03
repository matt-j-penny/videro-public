import Foundation
import Testing
@testable import EngineKit
import VideroCore

/// A host that answers measureText callbacks with a fixed advance per character and records what it was asked.
private final class FakeHost {
    var callbacks: [[String: Any]] = []
    var pending: [String] = []
    var failWith: String?

    var link: HostLink {
        HostLink(
            send: { [self] data in
                let callback = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
                callbacks.append(callback)
                if let failWith {
                    pending.append(#"{"error":"\#(failWith)"}"#)
                    return
                }
                let size = callback["size"] as? Double ?? 0
                let lines = (callback["text"] as? String ?? "").split(separator: "\n", omittingEmptySubsequences: false)
                let longest = lines.map(\.count).max() ?? 0
                pending.append(#"{"width":\#(Double(longest) * size * 0.5),"height":\#(Double(lines.count) * size * 1.2)}"#)
            },
            receive: { [self] in pending.isEmpty ? nil : pending.removeFirst() }
        )
    }
}

@Suite("Engine text and caption tools")
struct TextToolTests {
    private func json(_ response: EngineResponse) throws -> [String: Any] {
        let text = try #require(response.toolResult?.text)
        return try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    @Test func addTextsSizesTheBoxFromTheHostMeasurementAndUndoes() throws {
        let host = FakeHost()
        var fixture = try AgentToolTests.Fixture(host: host.link)
        defer { fixture.remove() }
        let response = fixture.call("add_texts", ["entries": [["startFrame": 0, "endFrame": 60, "content": "Hello"]]])
        #expect(response.toolResult?.isError == false, "\(response.toolResult?.text ?? "")")
        #expect(response.editState?.undoActionName == "Add Text (Agent)")

        let callback = try #require(host.callbacks.first)
        #expect(callback["callback"] as? String == "measureText")
        #expect(callback["id"] as? Int == 2)
        #expect(callback["text"] as? String == "Hello" && callback["fontName"] as? String == "Helvetica")
        #expect(callback["size"] as? Double == 96 && callback["maxWidth"] as? Double == 1728)

        let timeline = try #require(response.project?.timelines[0])
        #expect(timeline.tracks.map(\.type) == ["video", "audio"])
        #expect(timeline.tracks[0].clips.map(\.name) == ["Hello"])
        let file = try #require(fixture.engine.file?.timelines[0])
        let transform = file.tracks[0].clips[0].transform
        // 5 × 96 × 0.5 = 240 wide, 96 × 1.2 = 115.2 → 116 tall, plus 4 px slack.
        #expect(abs(transform.width - 244.0 / 1920) < 1e-9 && abs(transform.height - 120.0 / 1080) < 1e-9)

        let undo = fixture.call("undo")
        #expect(undo.project?.timelines[0].tracks.count == 1)
    }

    @Test func updateTextRefitsTheBoxAsOneUndoStep() throws {
        let host = FakeHost()
        var fixture = try AgentToolTests.Fixture(host: host.link)
        defer { fixture.remove() }
        _ = fixture.call("add_texts", ["entries": [["startFrame": 0, "endFrame": 60, "content": "Hi"]]])
        let clipId = try #require(fixture.engine.file?.timelines[0].tracks[0].clips.first?.id)

        let response = fixture.call("update_text", ["clipIds": [clipId], "content": "Hello there", "style": ["fontSize": 48]])
        #expect(response.toolResult?.isError == false, "\(response.toolResult?.text ?? "")")
        #expect(response.editState?.undoActionName == "Update Text (Agent)")
        #expect(try json(response)["changed"] as? Bool == true)
        let clip = try #require(fixture.engine.file?.timelines[0].tracks[0].clips.first)
        #expect(clip.textContent == "Hello there" && abs(clip.transform.width - 268.0 / 1920) < 1e-9)

        _ = fixture.call("undo")
        #expect(fixture.engine.file?.timelines[0].tracks[0].clips.first?.textContent == "Hi")
    }

    @Test func invalidTextArgumentsReturnAToolErrorWithoutAnEdit() throws {
        let host = FakeHost()
        var fixture = try AgentToolTests.Fixture(host: host.link)
        defer { fixture.remove() }
        let unknown = fixture.call("update_text", ["clipIds": ["talk"], "content": "x", "colour": "#fff"])
        #expect(unknown.toolResult?.isError == true && unknown.editState?.undoActionName == nil)

        let notText = fixture.call("update_text", ["clipIds": ["talk"], "content": "x"])
        #expect(notText.toolResult?.text == "update_text only applies to text clips: talk is audio")
        #expect(notText.editState?.undoActionName == nil)
        #expect(host.callbacks.isEmpty)
    }

    @Test func aMeasurementFailureIsAToolErrorWithoutAnEdit() throws {
        let host = FakeHost()
        host.failWith = "no fonts"
        var fixture = try AgentToolTests.Fixture(host: host.link)
        defer { fixture.remove() }
        let response = fixture.call("add_texts", ["entries": [["startFrame": 0, "endFrame": 60, "content": "Hello"]]])
        #expect(response.toolResult?.text == "Videro couldn't measure text: no fonts")
        #expect(response.editState?.undoActionName == nil)
        #expect(fixture.engine.file?.timelines[0].tracks.count == 1)
    }

    @Test func addCaptionsAsksForTranscriptsThenPlacesACaptionTrack() throws {
        let host = FakeHost()
        var fixture = try AgentToolTests.Fixture(host: host.link)
        defer { fixture.remove() }
        let first = fixture.call("add_captions")
        #expect(first.error == "transcripts_required")
        try CaptionsTabTests.writeTranscript(for: try #require(first.transcriptsNeeded?.first))

        let response = fixture.call("add_captions", ["maxWords": 2])
        #expect(response.toolResult?.isError == false, "\(response.toolResult?.text ?? "")")
        #expect(response.editState?.undoActionName == "Generate Captions (Agent)")
        let captions = try #require(fixture.engine.file?.timelines[0].tracks[0].clips)
        #expect(captions.map(\.textContent) == ["Hello there.", "General Kenobi."])
        #expect(Set(captions.map(\.captionGroupId)).count == 1 && captions[0].transform.centerY == 0.9)

        let undo = fixture.call("undo")
        #expect(undo.project?.timelines[0].tracks.count == 1)
    }

    @Test func addCaptionsRefusesWhatWindowsCannotDoBeforeTranscribing() throws {
        var fixture = try AgentToolTests.Fixture()
        defer { fixture.remove() }
        let subtitle = fixture.call("add_captions", ["subtitleMediaRef": "m"])
        #expect(subtitle.toolResult?.text == "add_captions: \"Talk.m4a\" is audio, not a subtitle file. Omit subtitleMediaRef to caption spoken audio.")
        let censor = fixture.call("add_captions", ["censorProfanity": true])
        #expect(censor.toolResult?.text.contains("censorProfanity isn't available") == true)
        #expect(censor.editState?.undoActionName == nil)
    }
}

@Suite("Engine Captions tab")
struct CaptionsTabTests {
    static func writeTranscript(for job: TranscriptJob) throws {
        let words = ["Hello", "there.", "General", "Kenobi."].enumerated().map { i, text in
            TranscriptionWord(text: text, start: Double(i) * 0.5, end: Double(i) * 0.5 + 0.4)
        }
        let transcript = TranscriptionResult(
            text: "Hello there. General Kenobi.", language: nil, words: words,
            segments: [TranscriptionSegment(text: "Hello there. General Kenobi.", start: 0, end: 1.9)]
        )
        try JSONEncoder().encode(transcript).write(to: URL(fileURLWithPath: job.outPath))
    }

    private static func send(_ fixture: inout AgentToolTests.Fixture, _ command: String, _ fields: [String: Any] = [:]) -> EngineResponse {
        fixture.engine.handle(line: AgentToolTests.Fixture.line(fields.merging(["id": 3, "command": command, "timelineId": fixture.timelineId]) { $1 }))
    }

    private static func encoded<T: Encodable>(_ value: T) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
    }

    @Test func generateAsksForTranscriptsThenPlacesTheTabsCaptionsAsOneUndoStep() throws {
        let host = FakeHost()
        var fixture = try AgentToolTests.Fixture(host: host.link)
        defer { fixture.remove() }
        var style = TextStyle.caption
        style.isBold = true
        let request: [String: Any] = [
            "transcriptDirectory": fixture.transcripts.path, "style": try Self.encoded(style), "centerX": 0.5, "centerY": 0.2,
            "preset": "wordPop", "maxWords": 2, "maximumGapSeconds": 0,
        ]
        let first = Self.send(&fixture, "generateCaptions", request)
        #expect(first.error == "transcripts_required" && fixture.engine.history.undoStack.isEmpty)
        try Self.writeTranscript(for: try #require(first.transcriptsNeeded?.first))

        let response = Self.send(&fixture, "generateCaptions", request)
        #expect(response.ok && response.editState?.undoActionName == "Generate Captions" && fixture.engine.history.undoStack.count == 1)
        let captions = try #require(fixture.engine.file?.timelines[0].tracks[0].clips)
        #expect(captions.map(\.textContent) == ["Hello there.", "General Kenobi."])
        #expect(captions.allSatisfy { $0.textStyle?.isBold == true && abs($0.transform.centerY - 0.2) < 1e-9 })
        #expect(captions[0].textAnimation?.preset == .wordPop)

        _ = Self.send(&fixture, "undo")
        #expect(fixture.engine.file?.timelines[0].tracks.count == 1)
    }

    @Test func generateRefusesInvalidLimitsWithoutAnEdit() throws {
        var fixture = try AgentToolTests.Fixture()
        defer { fixture.remove() }
        let base: [String: Any] = ["transcriptDirectory": fixture.transcripts.path, "style": try Self.encoded(TextStyle.caption), "centerX": 0.5, "centerY": 0.9]
        let words = Self.send(&fixture, "generateCaptions", base.merging(["maxWords": 0]) { $1 })
        let gap = Self.send(&fixture, "generateCaptions", base.merging(["maximumGapSeconds": 3]) { $1 })
        #expect(words.error == "invalid_request" && gap.error == "invalid_request" && fixture.engine.history.undoStack.isEmpty)
    }

    @Test func aSubtitleFilePlacesItsCuesAsOneCaptionGroupInOneUndoStep() throws {
        let host = FakeHost()
        let subtitle = MediaManifestEntry(id: "s", name: "Captions", type: .subtitle, source: .project(relativePath: "media/c.srt"), duration: 4)
        var fixture = try AgentToolTests.Fixture(extraMedia: [subtitle], host: host.link)
        defer { fixture.remove() }
        try Data("1\n00:00:01,000 --> 00:00:02,500\nFirst.\n\n2\n00:00:03,000 --> 00:00:04,000\nSecond.\n".utf8)
            .write(to: fixture.url.appendingPathComponent("media/c.srt"))

        let response = Self.send(&fixture, "addSubtitleCaptions", ["mediaId": "s"])
        #expect(response.editState?.undoActionName == "Add Captions" && fixture.engine.history.undoStack.count == 1)
        let captions = try #require(fixture.engine.file?.timelines[0].tracks[0].clips)
        #expect(captions.map(\.textContent) == ["First.", "Second."] && captions.map(\.startFrame) == [30, 90])
        #expect(Set(captions.map(\.captionGroupId)).count == 1)

        let agent = fixture.call("add_captions", ["subtitleMediaRef": "s"])
        #expect(agent.toolResult?.isError == false && agent.editState?.undoActionName == "Add Captions")
        let audio = Self.send(&fixture, "addSubtitleCaptions", ["mediaId": "m"])
        #expect(audio.error == "not_subtitle" && fixture.engine.history.undoStack.count == 2)
    }

    @Test func styleEditsFollowTheTextRulesAndResetToTheCaptionDefaults() throws {
        var fixture = try AgentToolTests.Fixture()
        defer { fixture.remove() }
        let style = try Self.encoded(TextStyle.caption)
        let bigger = Self.send(&fixture, "captionStyle", ["style": style, "textChange": ["kind": "field", "field": "fontSize", "value": 72]])
        #expect(bigger.captions?.style?.fontSize == 72)
        let reply = try #require(bigger.captions)
        let fields = try #require(try Self.encoded(reply) as? [String: Any])
        #expect((fields["fields"] as? [String: Any])?["fontSize"] as? Double == 72)

        let reset = Self.send(&fixture, "captionStyle", ["style": try Self.encoded(try #require(bigger.captions?.style)),
                                                         "textChange": ["kind": "reset", "fields": ["fontSize"]]])
        let outOfRange = Self.send(&fixture, "captionStyle", ["style": style, "textChange": ["kind": "field", "field": "fontSize", "value": -1]])
        #expect(reset.captions?.style?.fontSize == TextStyle.caption.fontSize && outOfRange.error == "invalid_value")
    }

    @Test func sourcesListTheSelectionsTargetsAndEachCaptionableTrack() throws {
        var fixture = try AgentToolTests.Fixture()
        defer { fixture.remove() }
        let sources = try #require(Self.send(&fixture, "captionSources", ["clipIds": ["talk"]]).captions?.sources)
        #expect(sources.automaticCount == 1 && sources.selectedTargetIds == ["talk"])
        #expect(sources.tracks.map(\.clipCount) == [1] && sources.tracks.map(\.designation) == ["A1"])
    }
}

@Suite("Engine host callbacks")
struct HostLinkTests {
    @Test func measureTextWritesOneCallbackLineAndReadsTheSize() throws {
        var sent: [Data] = []
        let link = HostLink(send: { sent.append($0) }, receive: { #"{"width":120.5,"height":40}"# })
        var style = TextStyle(fontName: "Inter-SemiBold", fontSize: 50, tracking: 2, lineSpacing: 10, isBold: true)
        style.widthScale = 1.5
        let size = try link.measureText(TextMeasurement(text: "Hi", style: style, renderSize: 100, maxWidth: nil), requestId: 7)
        #expect(size == TextSize(width: 120.5, height: 40))

        let line = try #require(sent.first)
        #expect(sent.count == 1 && line.last == 0x0A)
        let callback = try #require(JSONSerialization.jsonObject(with: line) as? [String: Any])
        #expect(callback["callback"] as? String == "measureText" && callback["id"] as? Int == 7)
        #expect(callback["fontName"] as? String == "Inter-SemiBold" && callback["bold"] as? Bool == true)
        #expect(callback["tracking"] as? Double == 4 && callback["lineSpacing"] as? Double == 20)
        #expect(callback["widthScale"] as? Double == 1.5 && callback["maxWidth"] == nil)
    }

    @Test(arguments: [nil, "not json", #"{"error":"font missing"}"#, #"{"width":-1,"height":2}"#])
    func unusableAnswersThrow(_ answer: String?) {
        let link = HostLink(send: { _ in }, receive: { answer })
        #expect(throws: ToolError.self) {
            try link.measureText(TextMeasurement(text: "Hi", style: TextStyle(), renderSize: 96, maxWidth: 100), requestId: 1)
        }
    }
}
