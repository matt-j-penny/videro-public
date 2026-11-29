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
        #expect(layers[0].status == .ready && layers[0].text?.content == "Title")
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

@Suite("Engine editing")
struct EngineEditingTests {
    private struct Project {
        let url: URL
        let timelineId: String
        var engine = Engine()

        init() throws {
            url = FileManager.default.temporaryDirectory.appendingPathComponent("edit-\(UUID().uuidString).videro", isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let video = Clip(id: "v", mediaRef: "m", startFrame: 0, durationFrames: 100, linkGroupId: "g")
            let audio = Clip(id: "a", mediaRef: "m", mediaType: .audio, startFrame: 0, durationFrames: 100, linkGroupId: "g")
            let other = Clip(id: "o", mediaRef: "m", startFrame: 0, durationFrames: 100)
            let timeline = Timeline(tracks: [
                Track(type: .video, clips: [video]), Track(type: .video, clips: [other]), Track(type: .audio, clips: [audio]),
            ])
            timelineId = timeline.id
            try JSONEncoder().encode(ProjectFile(timelines: [timeline], activeTimelineId: timeline.id))
                .write(to: url.appendingPathComponent(ProjectPackage.timelineFilename))
            _ = engine.handle(line: #"{"id":1,"command":"open","path":"\#(url.path)"}"#)
        }

        mutating func send(_ json: String) -> EngineResponse { engine.handle(line: json) }
        func clips(_ response: EngineResponse) -> [[String]] {
            response.project?.timelines[0].tracks.map { $0.clips.map(\.id) } ?? []
        }
        func remove() { try? FileManager.default.removeItem(at: url) }
    }

    @Test func splitCutsTheSelectedClipAndItsLinkedPartnerOnly() throws {
        var p = try Project()
        defer { p.remove() }
        let response = p.send(#"{"id":2,"command":"split","timelineId":"\#(p.timelineId)","clipIds":["v"],"frame":40}"#)
        #expect(response.ok && response.changed == true && response.clipIds?.count == 2)
        #expect(p.clips(response).map(\.count) == [2, 1, 2])
        #expect(response.editState == EditState(edited: true, undoActionName: "Split Clip", redoActionName: nil))
        let linked = try #require(response.project?.timelines[0].tracks[0].clips.first { $0.id == "v" }?.linkedClipIds)
        #expect(linked == ["a"])
    }

    @Test func undoAndRedoRestoreTheTimeline() {
        var p = try! Project()
        defer { p.remove() }
        _ = p.send(#"{"id":2,"command":"delete","timelineId":"\#(p.timelineId)","clipIds":["o"]}"#)
        let undone = p.send(#"{"id":3,"command":"undo"}"#)
        #expect(p.clips(undone) == [["v"], ["o"], ["a"]])
        #expect(undone.actionName == "Remove Clip" && undone.editState?.redoActionName == "Remove Clip")
        let redone = p.send(#"{"id":4,"command":"redo"}"#)
        #expect(p.clips(redone) == [["v"], ["a"]])
    }

    @Test(arguments: [
        #""command":"split","clipIds":["v"],"frame":0"#,
        #""command":"split","clipIds":["missing"],"frame":40"#,
        #""command":"delete","clipIds":["missing"]"#,
    ])
    func editsThatChangeNothingAreNotRecorded(fields: String) {
        var p = try! Project()
        defer { p.remove() }
        let response = p.send(#"{"id":2,"timelineId":"\#(p.timelineId)",\#(fields)}"#)
        #expect(response.ok && response.changed == false)
        #expect(response.editState == EditState(edited: false, undoActionName: nil, redoActionName: nil))
    }

    @Test func undoWithNothingToUndoIsANoOp() {
        var p = try! Project()
        defer { p.remove() }
        let response = p.send(#"{"id":2,"command":"undo"}"#)
        #expect(response.ok && response.changed == false)
    }

    @Test func saveWritesTheEditedProjectThatReopensTheSame() throws {
        var p = try Project()
        defer { p.remove() }
        _ = p.send(#"{"id":2,"command":"delete","timelineId":"\#(p.timelineId)","clipIds":["o"]}"#)
        let saved = p.send(#"{"id":3,"command":"save"}"#)
        #expect(saved.ok && saved.editState?.edited == false)

        let data = try Data(contentsOf: p.url.appendingPathComponent(ProjectPackage.timelineFilename))
        let reopened = try ProjectFile.decode(data)
        #expect(reopened.timelines[0].tracks.map { $0.clips.map(\.id) } == [["v"], ["a"]])
    }

    @Test func editsNeedAnOpenProject() {
        var engine = Engine()
        #expect(engine.handle(line: #"{"id":1,"command":"save"}"#).error == "no_project")
        #expect(engine.handle(line: #"{"id":1,"command":"delete","timelineId":"t","clipIds":["a"]}"#).error == "no_project")
    }
}

@Suite("Engine trim and move")
struct EngineTrimMoveTests {
    private struct Project {
        let url: URL
        let timelineId: String
        var engine = Engine()

        init(multicam: Bool = false) throws {
            url = FileManager.default.temporaryDirectory.appendingPathComponent("trim-\(UUID().uuidString).videro", isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            var video = Clip(id: "v", mediaRef: "m", startFrame: 100, durationFrames: 100, trimStartFrame: 50, trimEndFrame: 50, linkGroupId: "g")
            if multicam { video.multicamGroupId = "mc" }
            let audio = Clip(id: "a", mediaRef: "m", mediaType: .audio, startFrame: 100, durationFrames: 100, trimStartFrame: 50, trimEndFrame: 50, linkGroupId: "g")
            let neighbour = Clip(id: "n", mediaRef: "m", startFrame: 220, durationFrames: 100)
            let timeline = Timeline(tracks: [
                Track(type: .video, clips: [video, neighbour]), Track(type: .video), Track(type: .audio, clips: [audio]),
            ])
            timelineId = timeline.id
            try JSONEncoder().encode(ProjectFile(timelines: [timeline], activeTimelineId: timeline.id))
                .write(to: url.appendingPathComponent(ProjectPackage.timelineFilename))
            _ = engine.handle(line: #"{"id":1,"command":"open","path":"\#(url.path)"}"#)
        }

        mutating func send(_ fields: String) -> EngineResponse {
            engine.handle(line: #"{"id":2,"timelineId":"\#(timelineId)",\#(fields)}"#)
        }
        func remove() { try? FileManager.default.removeItem(at: url) }
    }

    private func spans(_ timeline: TimelineSummary?) -> [[[Int]]] {
        timeline?.tracks.map { $0.clips.map { [$0.startFrame, $0.durationFrames] } } ?? []
    }

    @Test func trimmingTheRightEdgeTrimsLinkedPartnersAndOverwritesTheNeighbour() throws {
        var p = try Project()
        defer { p.remove() }
        let response = p.send(#""command":"trim","clipId":"v","edge":"right","deltaFrames":40"#)
        #expect(response.changed == true && response.editState?.undoActionName == "Trim Clips")
        #expect(spans(response.project?.timelines[0]) == [[[100, 140], [240, 80]], [], [[100, 140]]])
    }

    @Test func withoutLinkingOnlyTheClipTrims() throws {
        var p = try Project()
        defer { p.remove() }
        let response = p.send(#""command":"trim","clipId":"v","edge":"left","deltaFrames":20,"linked":false"#)
        #expect(spans(response.project?.timelines[0]) == [[[120, 80], [220, 100]], [], [[100, 100]]])
    }

    @Test func previewsShowTheResultWithoutApplyingIt() throws {
        var p = try Project()
        defer { p.remove() }
        let preview = p.send(#""command":"trim","clipId":"v","edge":"right","deltaFrames":40,"preview":true"#)
        #expect(preview.changed == true && preview.project == nil)
        #expect(spans(preview.previewTimeline)[0] == [[100, 140], [240, 80]])
        #expect(preview.editState?.undoActionName == nil && preview.editState?.edited == false)
    }

    @Test func movingKeepsLinkedPartnersOnTheirRowsAndShiftsThemInTime() throws {
        var p = try Project()
        defer { p.remove() }
        let response = p.send(#""command":"move","clipIds":["v","a"],"leadClipId":"v","deltaFrames":-150,"trackDelta":1"#)
        #expect(response.changed == true && response.editState?.undoActionName == "Move Clips")
        #expect(spans(response.project?.timelines[0]) == [[[220, 100]], [[0, 100]], [[0, 100]]])
    }

    @Test func movingOntoAnIncompatibleTrackStaysOnTheRow() throws {
        var p = try Project()
        defer { p.remove() }
        let response = p.send(#""command":"move","clipIds":["n"],"leadClipId":"n","deltaFrames":0,"trackDelta":2"#)
        #expect(response.changed == true)
        #expect(spans(response.project?.timelines[0]).first?.contains([220, 100]) == false)
        #expect(spans(response.project?.timelines[0])[1] == [[220, 100]])
    }

    @Test func multicamClipsAreRefused() throws {
        var p = try Project(multicam: true)
        defer { p.remove() }
        #expect(p.send(#""command":"trim","clipId":"v","edge":"left","deltaFrames":5"#).error == "multicam_unsupported")
        #expect(p.send(#""command":"move","clipIds":["v"],"leadClipId":"v","deltaFrames":5"#).error == "multicam_unsupported")
    }

    @Test(arguments: [
        #""command":"trim","clipId":"v","edge":"middle","deltaFrames":5"#,
        #""command":"move","clipIds":["v"],"leadClipId":"x","deltaFrames":5"#,
    ])
    func malformedEditsAreRejected(fields: String) throws {
        var p = try Project()
        defer { p.remove() }
        #expect(p.send(fields).error == "invalid_request")
    }
}

@Suite("Engine audio plan")
struct EngineAudioPlanTests {
    @Test func plansAudibleClipsWithCoreGainsAndSkipsWhatItCannotPlay() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("audio-\(UUID().uuidString).videro", isDirectory: true)
        try FileManager.default.createDirectory(at: url.appendingPathComponent("media"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data().write(to: url.appendingPathComponent("media/a.wav"))
        let steady = Clip(id: "steady", mediaRef: "a", mediaType: .audio, startFrame: 0, durationFrames: 30, trimStartFrame: 15, volume: 0.5)
        let faded = Clip(id: "faded", mediaRef: "a", mediaType: .audio, startFrame: 30, durationFrames: 30, fadeInFrames: 10)
        let fast = Clip(id: "fast", mediaRef: "a", mediaType: .audio, startFrame: 60, durationFrames: 30, speed: 2)
        let offline = Clip(id: "offline", mediaRef: "gone", mediaType: .audio, startFrame: 0, durationFrames: 30)
        let timeline = Timeline(tracks: [
            Track(type: .video, clips: [Clip(id: "picture", mediaRef: "a", startFrame: 0, durationFrames: 30)]),
            Track(type: .audio, clips: [steady, faded, fast]),
            Track(type: .audio, clips: [offline]),
            Track(type: .audio, muted: true, clips: [Clip(id: "muted", mediaRef: "a", mediaType: .audio, startFrame: 0, durationFrames: 30)]),
        ])
        try JSONEncoder().encode(ProjectFile(timelines: [timeline], activeTimelineId: timeline.id))
            .write(to: url.appendingPathComponent(ProjectPackage.timelineFilename))
        var manifest = MediaManifest()
        manifest.entries = [MediaManifestEntry(id: "a", name: "a", type: .audio, source: .project(relativePath: "media/a.wav"), duration: 10)]
        try JSONEncoder().encode(manifest).write(to: url.appendingPathComponent(ProjectPackage.manifestFilename))

        var engine = Engine()
        _ = engine.handle(line: #"{"id":1,"command":"open","path":"\#(url.path)"}"#)
        let plan = try #require(engine.handle(line: #"{"id":2,"command":"audioPlan","timelineId":"\#(timeline.id)"}"#).audioPlan)

        #expect(plan.segments.map(\.clipId) == ["steady", "faded"])
        #expect(plan.segments[0].gain == 0.5 && plan.segments[0].gains == nil && plan.segments[0].sourceStartSeconds == 0.5)
        let fadedGains = try #require(plan.segments[1].gains)
        #expect(fadedGains.count == 30 && fadedGains[0] < fadedGains[9] && fadedGains[20] == 1)
        #expect(plan.skipped.map { "\($0.clipId):\($0.reason.rawValue)" } == ["fast:speed", "offline:offline"])
    }
}

@Suite("Engine snapping")
struct EngineSnapTests {
    private func project() throws -> (URL, String, Engine) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("snap-\(UUID().uuidString).videro", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let timeline = Timeline(tracks: [
            Track(type: .video, clips: [Clip(id: "a", mediaRef: "m", startFrame: 0, durationFrames: 100, trimEndFrame: 100)]),
            Track(type: .video, clips: [Clip(id: "b", mediaRef: "m", startFrame: 200, durationFrames: 50)]),
        ])
        try JSONEncoder().encode(ProjectFile(timelines: [timeline], activeTimelineId: timeline.id))
            .write(to: url.appendingPathComponent(ProjectPackage.timelineFilename))
        var engine = Engine()
        _ = engine.handle(line: #"{"id":1,"command":"open","path":"\#(url.path)"}"#)
        return (url, timeline.id, engine)
    }

    @Test func movesSnapAnyDraggedEdgeToNearbyEdges() throws {
        var (url, id, engine) = try project()
        defer { try? FileManager.default.removeItem(at: url) }
        // b's start lands 4 frames after a's end; 1 px per frame is within the 8 px threshold.
        let response = engine.handle(line: #"{"id":2,"command":"move","timelineId":"\#(id)","clipIds":["b"],"leadClipId":"b","deltaFrames":-96,"preview":true,"snap":{"pixelsPerFrame":1,"playheadFrame":500}}"#)
        #expect(response.deltaFrames == -100)
        #expect(response.snap == SnapReply(frame: 100, snappedTo: 100, probeOffset: 0))
    }

    @Test func trimsSnapTheMovingEdgeToThePlayhead() throws {
        var (url, id, engine) = try project()
        defer { try? FileManager.default.removeItem(at: url) }
        let response = engine.handle(line: #"{"id":2,"command":"trim","timelineId":"\#(id)","clipId":"a","edge":"right","deltaFrames":45,"snap":{"pixelsPerFrame":1,"playheadFrame":150}}"#)
        #expect(response.deltaFrames == 50 && response.snap?.frame == 150)
        #expect(response.project?.timelines[0].tracks[0].clips[0].durationFrames == 150)
    }

    @Test func farFromEverythingNothingSnaps() throws {
        var (url, id, engine) = try project()
        defer { try? FileManager.default.removeItem(at: url) }
        let response = engine.handle(line: #"{"id":2,"command":"move","timelineId":"\#(id)","clipIds":["b"],"leadClipId":"b","deltaFrames":-60,"preview":true,"snap":{"pixelsPerFrame":1,"playheadFrame":500}}"#)
        #expect(response.deltaFrames == -60 && response.snap?.frame == nil)
    }
}

@Suite("Engine projects and media")
struct EngineMediaTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("media-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func newProjectsOpenEmptyAndNeverOverwrite() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("Fresh.videro").path
        var engine = Engine()
        let created = engine.handle(line: #"{"id":1,"command":"newProject","path":"\#(path)"}"#)
        let project = try #require(created.project)
        #expect(project.timelines.count == 1 && project.timelines[0].tracks.isEmpty && project.media.isEmpty)
        #expect(engine.handle(line: #"{"id":2,"command":"newProject","path":"\#(path)"}"#).error == "project_exists")
        #expect(engine.handle(line: #"{"id":3,"command":"newProject","path":"\#(dir.appendingPathComponent("x").path)"}"#).error == "invalid_request")
    }

    @Test func importingThenAddingPlacesLinkedClipsAndSavesTheManifest() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let video = dir.appendingPathComponent("clip.mp4"), still = dir.appendingPathComponent("still.png")
        let notes = dir.appendingPathComponent("notes.txt")
        for url in [video, still, notes] { try Data().write(to: url) }
        var engine = Engine()
        let project = try #require(engine.handle(line: #"{"id":1,"command":"newProject","path":"\#(dir.appendingPathComponent("P.videro").path)"}"#).project)

        let imported = engine.handle(line: #"{"id":2,"command":"importMedia","items":[{"path":"\#(video.path)","durationSeconds":4,"hasAudio":true,"width":1920,"height":1080,"fps":30},{"path":"\#(still.path)"},{"path":"\#(notes.path)","durationSeconds":1},{"path":"\#(dir.path)/gone.mp4","durationSeconds":1}]}"#)
        let media = try #require(imported.project?.media)
        #expect(media.map(\.type) == ["video", "image"])
        #expect(media[1].durationSeconds == Defaults.imageDurationSeconds)
        #expect(imported.skippedPaths?.map(\.reason) == ["unsupported_type", "missing"])

        let added = engine.handle(line: #"{"id":3,"command":"addToTimeline","timelineId":"\#(project.activeTimelineId)","mediaIds":["\#(media[0].id)","\#(media[1].id)"],"frame":30}"#)
        let tracks = try #require(added.project?.timelines[0].tracks)
        #expect(tracks.map(\.type) == ["video", "audio"])
        #expect(tracks[0].clips.map { [$0.startFrame, $0.durationFrames] } == [[30, 120], [150, 150]])
        #expect(tracks[1].clips.count == 1 && tracks[0].clips[0].linkedClipIds == [tracks[1].clips[0].id])
        #expect(added.editState?.undoActionName == "Add Clips")

        _ = engine.handle(line: #"{"id":4,"command":"save"}"#)
        let manifest = try JSONDecoder().decode(MediaManifest.self, from: Data(contentsOf: dir.appendingPathComponent("P.videro/\(ProjectPackage.manifestFilename)")))
        #expect(manifest.entries.map(\.name) == ["clip.mp4", "still.png"])
        #expect(manifest.entries[0].source == .external(absolutePath: video.standardizedFileURL.path))
    }

    @Test func addingRequiresKnownMedia() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        var engine = Engine()
        let project = try #require(engine.handle(line: #"{"id":1,"command":"newProject","path":"\#(dir.appendingPathComponent("P.videro").path)"}"#).project)
        #expect(engine.handle(line: #"{"id":2,"command":"addToTimeline","timelineId":"\#(project.activeTimelineId)","mediaIds":["nope"],"frame":0}"#).error == "media_not_found")
    }
}

@Suite("Engine text layers")
struct EngineTextTests {
    @Test func textLayersCarryCasedContentAndTheFramesScaledStyle() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("text-\(UUID().uuidString).videro", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        var style = TextStyle()
        style.fontCase = .uppercase
        style.fontSize = 50
        style.fontScale = 2
        let clip = Clip(id: "t", mediaRef: "", mediaType: .text, startFrame: 0, durationFrames: 30, textContent: "Hello there", textStyle: style)
        let timeline = Timeline(tracks: [Track(type: .video, clips: [clip])])
        try JSONEncoder().encode(ProjectFile(timelines: [timeline], activeTimelineId: timeline.id))
            .write(to: url.appendingPathComponent(ProjectPackage.timelineFilename))
        var engine = Engine()
        _ = engine.handle(line: #"{"id":1,"command":"open","path":"\#(url.path)"}"#)
        let layer = try #require(engine.handle(line: #"{"id":2,"command":"frame","timelineId":"\#(timeline.id)","frame":3}"#).frame?.layers.first)
        #expect(layer.text?.content == "HELLO THERE")
        #expect(layer.text?.style.fontSize == 100 && layer.text?.style.fontScale == 1)
    }
}

@Suite("Engine clip properties")
struct EngineClipPropertyTests {
    private struct Project {
        let url: URL
        let timelineId: String
        var engine = Engine()

        init() throws {
            url = FileManager.default.temporaryDirectory.appendingPathComponent("props-\(UUID().uuidString).videro", isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let still = Clip(id: "v", mediaRef: "m", startFrame: 0, durationFrames: 100,
                             transform: Transform(centerX: 0.5, centerY: 0.5, width: 0.5, height: 0.5))
            var animated = Clip(id: "k", mediaRef: "m", startFrame: 100, durationFrames: 100)
            animated.upsertKeyframe(in: \.opacityTrack, frame: 100, value: 1.0)
            let audio = Clip(id: "a", mediaRef: "m", mediaType: .audio, startFrame: 0, durationFrames: 100)
            let timeline = Timeline(tracks: [Track(type: .video, clips: [still, animated]), Track(type: .audio, clips: [audio])])
            timelineId = timeline.id
            try JSONEncoder().encode(ProjectFile(timelines: [timeline], activeTimelineId: timeline.id))
                .write(to: url.appendingPathComponent(ProjectPackage.timelineFilename))
            _ = engine.handle(line: #"{"id":1,"command":"open","path":"\#(url.path)"}"#)
        }

        mutating func send(_ fields: String) -> EngineResponse {
            engine.handle(line: #"{"id":2,"timelineId":"\#(timelineId)",\#(fields)}"#)
        }
        mutating func values(_ id: String, frame: Int = 50) -> ClipPropertyValues? {
            send(#""command":"clipProperties","clipIds":["\#(id)"],"frame":\#(frame)"#).clipProperties?.first
        }
        func remove() { try? FileManager.default.removeItem(at: url) }
    }

    @Test func staticOpacityChangesAsOneUndoStep() throws {
        var p = try Project()
        defer { p.remove() }
        let response = p.send(#""command":"setClipProperty","clipIds":["v"],"frame":50,"property":"opacity","value":0.25"#)
        #expect(response.changed == true && response.editState?.undoActionName == "Change Opacity")
        #expect(p.values("v")?.opacity == 0.25)
        _ = p.send(#""command":"undo""#)
        #expect(p.values("v")?.opacity == 1)
    }

    @Test func animatedOpacitySetsAKeyframeAtTheFrameOnlyInsideTheClip() throws {
        var p = try Project()
        defer { p.remove() }
        #expect(p.values("k", frame: 150)?.animated == ["opacity"])
        _ = p.send(#""command":"setClipProperty","clipIds":["k"],"frame":200,"property":"opacity","value":0"#)
        #expect(p.values("k", frame: 199)?.opacity == 1)
        let outside = p.send(#""command":"setClipProperty","clipIds":["k"],"frame":50,"property":"opacity","value":0"#)
        #expect(outside.changed == false && outside.editState?.undoActionName == nil)
    }

    @Test func volumeIsSetInDecibelsOnAudioClipsOnly() throws {
        var p = try Project()
        defer { p.remove() }
        _ = p.send(#""command":"setClipProperty","clipIds":["a"],"frame":50,"property":"volume","value":-6"#)
        #expect(abs((p.values("a")?.volumeDb ?? 0) + 6) < 1e-9)
        #expect(p.values("v")?.volumeDb == nil)
        let refused = p.send(#""command":"setClipProperty","clipIds":["v","a"],"frame":50,"property":"volume","value":-6"#)
        #expect(refused.error == "property_unsupported")
        #expect(abs((p.values("a")?.volumeDb ?? 0) + 6) < 1e-9)
    }

    @Test func positionMovesOneAxisAndKeepsTheOther() throws {
        var p = try Project()
        defer { p.remove() }
        _ = p.send(#""command":"setClipProperty","clipIds":["v"],"frame":50,"property":"position","x":0"#)
        let values = p.values("v")
        #expect(values?.x == 0 && values?.y == 0.25)
    }

    @Test(arguments: [
        #""property":"opacity","value":1.5"#,
        #""property":"opacity""#,
        #""property":"volume","value":20"#,
        #""property":"position""#,
        #""property":"position","y":11"#,
    ])
    func outOfRangeValuesAreRejectedWithoutChanges(fields: String) throws {
        var p = try Project()
        defer { p.remove() }
        let response = p.send(#""command":"setClipProperty","clipIds":["v"],"frame":50,\#(fields)"#)
        #expect(response.error == "invalid_value" && response.editState == nil)
        #expect(p.values("v")?.opacity == 1 && p.values("v")?.x == 0.25)
    }

    @Test func settingTheCurrentValueIsANoOp() throws {
        var p = try Project()
        defer { p.remove() }
        let response = p.send(#""command":"setClipProperty","clipIds":["v"],"frame":50,"property":"opacity","value":1"#)
        #expect(response.changed == false && response.editState?.undoActionName == nil)
    }

    @Test func rotationAndScaleSetTheTransformAsOneStepEach() throws {
        var p = try Project()
        defer { p.remove() }
        let rotate = p.send(#""command":"setClipProperty","clipIds":["v"],"frame":20,"property":"rotation","value":45"#)
        #expect(rotate.ok && rotate.editState?.undoActionName == "Change Rotation")
        let scale = p.send(#""command":"setClipProperty","clipIds":["v"],"frame":20,"property":"scale","value":0.25"#)
        #expect(scale.ok && scale.editState?.undoActionName == "Change Scale")
        let values = p.values("v", frame: 20)
        #expect(values?.rotation == 45 && values?.scale == 0.25)
        #expect(p.values("a")?.scale == nil)
        let tooBig = p.send(#""command":"setClipProperty","clipIds":["v"],"frame":20,"property":"scale","value":1000"#)
        #expect(tooBig.error == "invalid_value")
    }
}
