import Foundation
import Testing
@testable import EngineKit
import VideroCore

@Suite("Engine")
struct EngineTests {
    private struct Fixture {
        let url: URL
        let timelineId: String

        init(writeMedia: Bool = true) throws {
            url = FileManager.default.temporaryDirectory
                .appendingPathComponent("engine-\(UUID().uuidString).videro", isDirectory: true)
            try FileManager.default.createDirectory(at: url.appendingPathComponent("media"), withIntermediateDirectories: true)
            if writeMedia {
                try Data().write(to: url.appendingPathComponent("media/a.mov"))
            }
            let top = Clip(id: "text", mediaRef: "", mediaType: .text, startFrame: 0, durationFrames: 30, textContent: "Title")
            let video = Clip(id: "video", mediaRef: "a", startFrame: 10, durationFrames: 60, trimStartFrame: 30)
            let timeline = Timeline(name: "Main", tracks: [
                Track(type: .video, clips: [top]),
                Track(type: .video, clips: [video]),
            ])
            timelineId = timeline.id
            let file = ProjectFile(timelines: [timeline], activeTimelineId: timeline.id)
            try JSONEncoder().encode(file).write(to: url.appendingPathComponent(ProjectPackage.timelineFilename))
            var manifest = MediaManifest()
            manifest.entries = [MediaManifestEntry(id: "a", name: "Interview.mov", type: .video,
                                                   source: .project(relativePath: "media/a.mov"), duration: 10)]
            try JSONEncoder().encode(manifest).write(to: url.appendingPathComponent(ProjectPackage.manifestFilename))
        }

        func remove() { try? FileManager.default.removeItem(at: url) }
    }

    private func request(_ fields: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: fields), as: UTF8.self)
    }

    @Test func openSummarizesTimelinesTracksAndClips() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        var engine = Engine()
        let response = engine.handle(line: request(["id": 1, "command": "open", "path": fixture.url.path]))
        let project = try #require(response.project)
        #expect(response.ok && response.id == 1)
        #expect(project.activeTimelineId == fixture.timelineId)
        let timeline = try #require(project.timelines.first)
        #expect(timeline.name == "Main" && timeline.durationFrames == 70)
        #expect(timeline.tracks.map { $0.clips.map(\.name) } == [["Title"], ["Interview.mov"]])
    }

    @Test func frameListsLayersTopFirstWithCoreSourceTime() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        var engine = Engine()
        _ = engine.handle(line: request(["id": 1, "command": "open", "path": fixture.url.path]))
        let response = engine.handle(line: request(["id": 2, "command": "frame", "timelineId": fixture.timelineId, "frame": 25]))
        let layers = try #require(response.frame?.layers)
        #expect(layers.map(\.clipId) == ["text", "video"])
        #expect(layers[0].status == .unsupported)
        #expect(layers[1].status == .ready)
        #expect(layers[1].path?.hasSuffix("media/a.mov") == true)
        #expect(layers[1].sourceSeconds == 1.5)
    }

    @Test func missingMediaIsReportedOffline() throws {
        let fixture = try Fixture(writeMedia: false)
        defer { fixture.remove() }
        var engine = Engine()
        _ = engine.handle(line: request(["id": 1, "command": "open", "path": fixture.url.path]))
        let response = engine.handle(line: request(["id": 2, "command": "frame", "timelineId": fixture.timelineId, "frame": 40]))
        #expect(response.frame?.layers.map(\.status) == [.offline])
    }

    @Test(arguments: [
        (#"not json"#, "invalid_request"),
        (#"{"id": 1, "command": "export"}"#, "unknown_command"),
        (#"{"id": 1, "command": "open"}"#, "invalid_request"),
        (#"{"id": 1, "command": "frame", "timelineId": "t", "frame": 0}"#, "no_project"),
        (#"{"id": 1, "command": "open", "path": "/nonexistent/x.videro"}"#, "project_unreadable"),
    ])
    func failuresReturnStableCodes(line: String, code: String) {
        var engine = Engine()
        let response = engine.handle(line: line)
        #expect(!response.ok && response.error == code)
    }

    @Test func unknownTimelineIsAnError() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        var engine = Engine()
        _ = engine.handle(line: request(["id": 1, "command": "open", "path": fixture.url.path]))
        let response = engine.handle(line: request(["id": 2, "command": "frame", "timelineId": "missing", "frame": 0]))
        #expect(response.error == "timeline_not_found")
    }
}

@Suite("Engine placement")
struct EnginePlacementTests {
    @Test func placementComesFromTheClipTransformAndFades() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("engine-\(UUID().uuidString).videro", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        var clip = Clip(id: "pip", mediaRef: "a", startFrame: 0, durationFrames: 100, fadeInFrames: 10)
        clip.transform.centerX = 0.75
        clip.transform.centerY = 0.25
        clip.transform.width = 0.3
        clip.transform.height = 0.3
        clip.transform.rotation = 15
        let timeline = Timeline(tracks: [Track(type: .video, clips: [clip])])
        try JSONEncoder().encode(ProjectFile(timelines: [timeline], activeTimelineId: timeline.id))
            .write(to: url.appendingPathComponent(ProjectPackage.timelineFilename))

        var engine = Engine()
        _ = engine.handle(line: #"{"id":1,"command":"open","path":"\#(url.path)"}"#)
        let layer = try #require(engine.handle(line: #"{"id":2,"command":"frame","timelineId":"\#(timeline.id)","frame":5}"#).frame?.layers.first)
        let p = layer.placement
        #expect(abs(p.x - 0.6) < 1e-9 && abs(p.y - 0.1) < 1e-9)
        #expect(p.width == 0.3 && p.height == 0.3 && p.rotationDegrees == 15)
        #expect(abs(p.opacity - clip.opacityAt(frame: 5)) < 1e-12 && p.opacity < 1)
    }
}

@Suite("Engine timecodes")
struct EngineTimecodeTests {
    @Test func formatsFramesWithCore() {
        var engine = Engine()
        let response = engine.handle(line: #"{"id":1,"command":"timecodes","fps":30,"frames":[0,45,108000]}"#)
        #expect(response.timecodes == ["00:00:00:00", "00:00:01:15", "01:00:00:00"])
    }

    @Test(arguments: [#"{"id":1,"command":"timecodes","fps":0,"frames":[1]}"#, #"{"id":1,"command":"timecodes","fps":30}"#])
    func rejectsInvalidRequests(line: String) {
        var engine = Engine()
        #expect(engine.handle(line: line).error == "invalid_request")
    }
}

@Suite("Engine source times")
struct EngineSourceTimeTests {
    @Test func mapsFramesPerClipThroughCore() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("engine-\(UUID().uuidString).videro", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let clip = Clip(id: "c", mediaRef: "a", startFrame: 30, durationFrames: 60, trimStartFrame: 15, speed: 2)
        let timeline = Timeline(tracks: [Track(type: .video, clips: [clip])])
        try JSONEncoder().encode(ProjectFile(timelines: [timeline], activeTimelineId: timeline.id))
            .write(to: url.appendingPathComponent(ProjectPackage.timelineFilename))
        var engine = Engine()
        _ = engine.handle(line: #"{"id":1,"command":"open","path":"\#(url.path)"}"#)
        let response = engine.handle(line: #"{"id":2,"command":"sourceTimes","timelineId":"\#(timeline.id)","clips":[{"clipId":"c","frames":[30,45,90]},{"clipId":"missing","frames":[1]}]}"#)
        let times = try #require(response.sourceTimes)
        #expect(times[0] == [clip.sourceSeconds(atTimelineFrame: 30, fps: 30), clip.sourceSeconds(atTimelineFrame: 45, fps: 30), nil])
        #expect(times[1] == [nil])
    }
}
