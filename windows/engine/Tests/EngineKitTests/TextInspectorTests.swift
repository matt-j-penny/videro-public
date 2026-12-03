import Foundation
import Testing
@testable import EngineKit
import VideroCore

@Suite("Engine Text and Audio inspector")
struct TextInspectorTests {
    /// Answers every measureText callback with a box half the render size per character.
    private final class Measurer {
        var pending: [String] = []
        var link: HostLink {
            HostLink(
                send: { [self] data in
                    let callback = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
                    let size = callback["size"] as? Double ?? 0, count = (callback["text"] as? String ?? "").count
                    pending.append(#"{"width":\#(Double(count) * size * 0.5),"height":\#(size * 1.2)}"#)
                },
                receive: { [self] in pending.isEmpty ? nil : pending.removeFirst() }
            )
        }
    }

    struct Fixture {
        let url: URL
        let timelineId: String
        var engine: Engine

        init(host: HostLink) throws {
            engine = Engine(host: host)
            url = FileManager.default.temporaryDirectory.appendingPathComponent("text-\(UUID().uuidString).videro", isDirectory: true)
            try FileManager.default.createDirectory(at: url.appendingPathComponent("media"), withIntermediateDirectories: true)
            try Data([1]).write(to: url.appendingPathComponent("media/talk.m4a"))
            var title = Clip(id: "title", mediaRef: "", mediaType: .text, sourceClipType: .text, startFrame: 0, durationFrames: 60)
            title.textContent = "Hey"
            title.textStyle = TextStyle(fontSize: 100)
            let talk = Clip(id: "talk", mediaRef: "m", mediaType: .audio, startFrame: 0, durationFrames: 30)
            let timeline = Timeline(name: "Main", fps: 30, tracks: [Track(type: .video, clips: [title]), Track(type: .audio, clips: [talk])])
            timelineId = timeline.id
            try JSONEncoder().encode(ProjectFile(timelines: [timeline], activeTimelineId: timeline.id))
                .write(to: url.appendingPathComponent(ProjectPackage.timelineFilename))
            var manifest = MediaManifest()
            manifest.entries = [MediaManifestEntry(id: "m", name: "Talk.m4a", type: .audio,
                                                   source: .project(relativePath: "media/talk.m4a"), duration: 10, hasAudio: true)]
            try JSONEncoder().encode(manifest).write(to: url.appendingPathComponent(ProjectPackage.manifestFilename))
            _ = engine.handle(line: Self.line(["id": 1, "command": "open", "path": url.path]))
        }

        static func line(_ fields: [String: Any]) -> String {
            String(decoding: try! JSONSerialization.data(withJSONObject: fields), as: UTF8.self)
        }

        mutating func send(_ command: String, _ fields: [String: Any]) -> EngineResponse {
            engine.handle(line: Self.line(fields.merging(["id": 2, "command": command, "timelineId": timelineId]) { $1 }))
        }

        mutating func text(_ change: [String: Any], live: Bool = false) -> EngineResponse {
            send("text", ["clipIds": ["title"], "textChange": change, "live": live])
        }

        mutating func style() -> TextStyle? {
            send("frame", ["frame": 10]).frame?.layers.first?.text?.style
        }

        func remove() { try? FileManager.default.removeItem(at: url) }
    }

    @Test func committedStyleFieldIsOneUndoStep() throws {
        let host = Measurer()
        var f = try Fixture(host: host.link)
        defer { f.remove() }
        let response = f.text(["kind": "field", "field": "tracking", "value": 12])
        #expect(response.changed == true && response.editState?.undoActionName == "Change Clip Property")
        #expect(f.style()?.tracking == 12)
        _ = f.send("undo", [:])
        #expect(f.style()?.tracking == 0)
        #expect(f.engine.editState.undoActionName == nil)
    }

    @Test func liveEditShowsInTheFrameWithoutRecording() throws {
        let host = Measurer()
        var f = try Fixture(host: host.link)
        defer { f.remove() }
        let live = f.text(["kind": "field", "field": "fontSize", "value": 200], live: true)
        #expect(live.ok && live.changed == nil)
        #expect(f.style()?.fontSize == 200)
        #expect(f.engine.editState.undoActionName == nil)
        _ = f.send("inspectorCancel", ["clipIds": ["title"]])
        #expect(f.style()?.fontSize == 100)
    }

    @Test func outOfRangeFieldIsRefusedBeforeAnyChange() throws {
        let host = Measurer()
        var f = try Fixture(host: host.link)
        defer { f.remove() }
        let response = f.text(["kind": "field", "field": "outlineWidth", "value": 400])
        #expect(response.error == "invalid_value" && f.engine.editState.undoActionName == nil)
    }

    @Test func textSizeDragCommitsAsOneChangeTextSizeStep() throws {
        let host = Measurer()
        var f = try Fixture(host: host.link)
        defer { f.remove() }
        for size in [120.0, 140, 160] {
            _ = f.send("setClipProperty", ["clipIds": ["title"], "frame": 10, "property": "textSize", "value": size, "live": true])
        }
        #expect(f.engine.editState.undoActionName == nil)
        let commit = f.send("setClipProperty", ["clipIds": ["title"], "frame": 10, "property": "textSize", "value": 160])
        #expect(commit.editState?.undoActionName == "Change Text Size")
        #expect(f.send("clipProperties", ["clipIds": ["title"], "frame": 10]).clipProperties?.first?.textSize == 160)
    }

    @Test func tiltedTextCarriesItsProjectedCorners() throws {
        let host = Measurer()
        var f = try Fixture(host: host.link)
        defer { f.remove() }
        _ = f.send("setClipProperty", ["clipIds": ["title"], "frame": 10, "property": "tiltY", "value": 30])
        let corners = try #require(f.send("frame", ["frame": 10]).frame?.layers.first?.placement.tiltCorners)
        #expect(corners.count == 8 && corners != [0, 0, 1, 0, 1, 1, 0, 1])
    }

    @Test func fadeOutReachesSilenceAtTheClipEnd() throws {
        let host = Measurer()
        var f = try Fixture(host: host.link)
        defer { f.remove() }
        let fade = f.send("setClipProperty", ["clipIds": ["talk"], "frame": 0, "property": "fadeOut", "value": 0.5])
        #expect(fade.editState?.undoActionName == "Change Fade Out")
        let gains = try #require(f.send("audioPlan", [:]).audioPlan?.segments.first?.gains)
        #expect(gains.count == 31 && gains.last == 0 && gains.first == 1)
    }

    @Test func fadeLongerThanTheClipIsRefused() throws {
        let host = Measurer()
        var f = try Fixture(host: host.link)
        defer { f.remove() }
        let response = f.send("setClipProperty", ["clipIds": ["talk"], "frame": 0, "property": "fadeIn", "value": 2])
        #expect(response.error == "invalid_value")
    }
}
