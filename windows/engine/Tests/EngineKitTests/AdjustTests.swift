import Foundation
import Testing
@testable import EngineKit
import VideroCore

@Suite("Engine Adjust inspector and color tools")
struct AdjustTests {
    struct Fixture {
        let url: URL
        let timelineId: String
        var engine: Engine

        init(host: HostLink = .unavailable) throws {
            engine = Engine(host: host)
            url = FileManager.default.temporaryDirectory.appendingPathComponent("adjust-\(UUID().uuidString).videro", isDirectory: true)
            try FileManager.default.createDirectory(at: url.appendingPathComponent("media"), withIntermediateDirectories: true)
            try Data([1]).write(to: url.appendingPathComponent("media/shot.mp4"))
            let shot = Clip(id: "shot", mediaRef: "m", startFrame: 0, durationFrames: 100)
            let timeline = Timeline(name: "Main", fps: 30, tracks: [Track(type: .video, clips: [shot])])
            timelineId = timeline.id
            try JSONEncoder().encode(ProjectFile(timelines: [timeline], activeTimelineId: timeline.id))
                .write(to: url.appendingPathComponent(ProjectPackage.timelineFilename))
            var manifest = MediaManifest()
            manifest.entries = [MediaManifestEntry(id: "m", name: "Shot.mp4", type: .video, source: .project(relativePath: "media/shot.mp4"),
                                                   duration: 10, sourceWidth: 1920, sourceHeight: 1080, hasAudio: false)]
            try JSONEncoder().encode(manifest).write(to: url.appendingPathComponent(ProjectPackage.manifestFilename))
            _ = engine.handle(line: Self.line(["id": 1, "command": "open", "path": url.path]))
        }

        static func line(_ fields: [String: Any]) -> String {
            String(decoding: try! JSONSerialization.data(withJSONObject: fields), as: UTF8.self)
        }

        mutating func adjust(_ change: [String: Any], live: Bool = false) -> EngineResponse {
            engine.handle(line: Self.line(["id": 3, "command": "adjust", "timelineId": timelineId, "clipIds": ["shot"], "frame": 0,
                                           "change": change, "live": live]))
        }

        mutating func look() -> LayerLook? {
            engine.handle(line: Self.line(["id": 4, "command": "frame", "timelineId": timelineId, "frame": 10])).frame?.layers.first?.look
        }

        func remove() { try? FileManager.default.removeItem(at: url) }
    }

    @Test func committedParamIsOneUndoStepAndReachesTheFrameLook() throws {
        var f = try Fixture()
        defer { f.remove() }
        let response = f.adjust(["kind": "param", "actionName": "Change Exposure", "effectId": "color.exposure", "key": "ev", "value": 1])
        #expect(response.changed == true)
        #expect(response.editState?.undoActionName == "Change Exposure")
        #expect(f.look()?.effects.map(\.type) == ["color.exposure"])
    }

    @Test func liveDragShowsInTheFrameWithoutAnUndoStep() throws {
        var f = try Fixture()
        defer { f.remove() }
        let live = f.adjust(["kind": "params", "actionName": "Adjust Lift", "effectId": "color.wheels", "values": ["lift_x": 0.5, "lift_y": 0]], live: true)
        #expect(live.ok && live.changed == nil)
        #expect(f.look()?.effects.first?.wheels != nil)
        _ = f.engine.handle(line: Fixture.line(["id": 5, "command": "inspectorCancel", "clipIds": ["shot"]]))
        #expect(f.look()?.effects.isEmpty == true)
        #expect(f.engine.editState.undoActionName == nil)
    }

    @Test func liveCurveDragAnswersWithTheLiveCurveShape() throws {
        var f = try Fixture()
        defer { f.remove() }
        let live = f.adjust(["kind": "curve", "actionName": "Edit Curves", "channel": "master",
                             "points": [["x": 0, "y": 0], ["x": 0.5, "y": 0.75], ["x": 1, "y": 1]]], live: true)
        let samples = try #require(live.adjust?.looks?.first?.curveSamples["master"])
        #expect(samples.count == ClipLookState.curveSampleCount)
        #expect(abs(samples[samples.count / 2] - 0.75) < 1e-9)
    }

    @Test func blurSetsTheClipBlurAndZeroRemovesIt() throws {
        var f = try Fixture()
        defer { f.remove() }
        _ = f.adjust(["kind": "blur", "actionName": "Change Blur", "value": 8])
        #expect(f.look()?.effects.first?.values["radius"] == 8)
        _ = f.adjust(["kind": "blur", "actionName": "Change Blur", "value": 0])
        #expect(f.look()?.effects.isEmpty == true)
    }

    @Test func maskFieldsAreValidatedByTheRangesTheLayoutReports() throws {
        var f = try Fixture()
        defer { f.remove() }
        let added = f.adjust(["kind": "addMask", "actionName": "Add Mask", "shape": "ellipse"])
        let maskId = try #require(added.adjust?.maskId)
        let width = try #require(Engine.maskFields.first { $0.key == "width" })
        let refused = f.adjust(["kind": "updateMask", "actionName": "Change Mask", "maskId": maskId, "values": ["width": width.max + 1]])
        #expect(refused.error == "invalid_value")
        let changed = f.adjust(["kind": "updateMask", "actionName": "Change Mask", "maskId": maskId, "values": ["width": width.max, "cutOut": 1]])
        #expect(changed.changed == true)
        #expect(f.look()?.masks.first?.geometry.width == width.max)
    }

    @Test func outOfRangeValuesAreRefusedBeforeAnyChange() throws {
        var f = try Fixture()
        defer { f.remove() }
        let response = f.adjust(["kind": "param", "actionName": "Change Contrast", "effectId": "color.contrast", "key": "amount", "value": 9])
        #expect(response.error == "invalid_value")
        #expect(f.engine.editState.undoActionName == nil)
    }

    @Test func frameLayersCarryTheSourceSize() throws {
        var f = try Fixture()
        defer { f.remove() }
        let layer = f.engine.handle(line: Fixture.line(["id": 4, "command": "frame", "timelineId": f.timelineId, "frame": 0])).frame?.layers.first
        #expect(layer?.sourceWidth == 1920 && layer?.sourceHeight == 1080)
        #expect(layer?.look?.blendMode == .normal)
    }

    @Test func applyColorRunsAsAnAgentTool() throws {
        var f = try Fixture()
        defer { f.remove() }
        let response = f.engine.handle(line: Fixture.line([
            "id": 2, "command": "callTool", "tool": "apply_color", "timelineId": f.timelineId, "frame": 0,
            "arguments": Fixture.line(["clipIds": ["shot"], "saturation": 1.4]), "transcriptDirectory": f.url.path,
        ]))
        #expect(response.toolResult?.isError == false)
        #expect(f.look()?.effects.first?.values["amount"] == 1.4)
    }

    @Test func inspectColorMeasuresWhatTheAppRenders() throws {
        let grid = ColorScopes.gridEdge
        let pixels = Data((0..<(grid * grid)).flatMap { _ in [UInt8(255), 0, 0, 255] }).base64EncodedString()
        var callbacks: [[String: Any]] = []
        let host = HostLink(send: { data in
            callbacks.append((try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:])
        }, receive: { #"{"jpeg":"AAAA","pixels":"\#(pixels)"}"# })
        var f = try Fixture(host: host)
        defer { f.remove() }
        let response = f.engine.handle(line: Fixture.line([
            "id": 2, "command": "callTool", "tool": "inspect_color", "timelineId": f.timelineId, "frame": 0,
            "arguments": Fixture.line(["clipId": "shot"]), "transcriptDirectory": f.url.path,
        ]))
        #expect(response.toolResult?.isError == false)
        #expect(response.toolResult?.images?.first?.base64 == "AAAA")
        #expect(callbacks.first?["callback"] as? String == "renderLook")
        #expect(callbacks.first?["sourceSeconds"] as? Double == 50.0 / 30)
        #expect(response.toolResult?.text.contains("\"warmCool\"") == true)
    }
}
