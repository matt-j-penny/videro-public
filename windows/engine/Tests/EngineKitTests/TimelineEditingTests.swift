import Foundation
import Testing
@testable import EngineKit
import VideroCore

/// Two butted video clips with linked audio, plus a title on the top track.
@Suite("Engine timeline editing")
struct TimelineEditingTests {
    struct Fixture {
        let url: URL
        let timelineId: String
        var engine = Engine()

        init() throws {
            url = FileManager.default.temporaryDirectory.appendingPathComponent("editing-\(UUID().uuidString).videro", isDirectory: true)
            try FileManager.default.createDirectory(at: url.appendingPathComponent("media"), withIntermediateDirectories: true)
            try Data([1]).write(to: url.appendingPathComponent("media/a.mov"))
            let v1 = Clip(id: "v1", mediaRef: "a", startFrame: 0, durationFrames: 60, trimStartFrame: 30, trimEndFrame: 150, linkGroupId: "g1")
            let a1 = Clip(id: "a1", mediaRef: "a", mediaType: .audio, sourceClipType: .video, startFrame: 0, durationFrames: 60,
                          trimStartFrame: 30, trimEndFrame: 150, linkGroupId: "g1")
            let v2 = Clip(id: "v2", mediaRef: "a", startFrame: 60, durationFrames: 60, trimStartFrame: 90, trimEndFrame: 90, linkGroupId: "g2")
            let a2 = Clip(id: "a2", mediaRef: "a", mediaType: .audio, sourceClipType: .video, startFrame: 60, durationFrames: 60,
                          trimStartFrame: 90, trimEndFrame: 90, linkGroupId: "g2")
            let title = Clip(id: "t", mediaRef: "", mediaType: .text, startFrame: 0, durationFrames: 30, textContent: "Title")
            let timeline = Timeline(name: "Main", fps: 30, tracks: [
                Track(type: .video, clips: [title]),
                Track(type: .video, clips: [v1, v2]),
                Track(type: .audio, clips: [a1, a2]),
            ])
            timelineId = timeline.id
            try JSONEncoder().encode(ProjectFile(timelines: [timeline], activeTimelineId: timeline.id))
                .write(to: url.appendingPathComponent(ProjectPackage.timelineFilename))
            var manifest = MediaManifest()
            manifest.entries = [MediaManifestEntry(id: "a", name: "Talk.mov", type: .video, source: .project(relativePath: "media/a.mov"),
                                                   duration: 10, hasAudio: true)]
            try JSONEncoder().encode(manifest).write(to: url.appendingPathComponent(ProjectPackage.manifestFilename))
            _ = engine.handle(line: Self.line(["id": 1, "command": "open", "path": url.path]))
        }

        static func line(_ fields: [String: Any]) -> String {
            String(decoding: try! JSONSerialization.data(withJSONObject: fields), as: UTF8.self)
        }

        @discardableResult
        mutating func send(_ command: String, _ fields: [String: Any] = [:]) -> EngineResponse {
            engine.handle(line: Self.line(["id": 2, "command": command, "timelineId": timelineId].merging(fields) { $1 }))
        }

        var timeline: Timeline { engine.file!.timelines.first { $0.id == timelineId }! }
        func clip(_ id: String) -> Clip? { timeline.clip(id: id) }
        func remove() { try? FileManager.default.removeItem(at: url) }
    }

    @Test func tracksAddRenameFlagResizeReorderAndRemoveAsOneUndoStepEach() throws {
        var f = try Fixture()
        defer { f.remove() }
        f.send("addTrack", ["type": "audio"])
        #expect(f.timeline.tracks.map(\.type) == [.video, .video, .audio, .audio])
        let added = f.timeline.tracks[3].id
        f.send("renameTrack", ["trackId": added, "name": " Music "])
        #expect(f.timeline.tracks[3].name == "Music")
        #expect(!f.send("renameTrack", ["trackId": added, "name": "a\nb"]).ok)
        f.send("setTrackFlag", ["trackId": added, "flag": "muted"])
        #expect(f.timeline.tracks[3].muted && f.engine.editState.undoActionName == "Mute Track")
        let preview = f.send("setTrackHeight", ["trackId": added, "height": 500, "preview": true])
        #expect(preview.previewTimeline?.tracks[3].height == Double(TrackSize.maxHeight) && f.timeline.tracks[3].displayHeight == TrackSize.defaultHeight)
        f.send("setTrackHeight", ["trackId": added, "height": 80])
        #expect(f.timeline.tracks[3].displayHeight == 80)
        // Audio stays below video however far it is dragged.
        f.send("reorderTrack", ["trackId": added, "toIndex": 0])
        #expect(f.timeline.tracks[2].id == added)
        f.send("removeTracks", ["trackIds": [added]])
        #expect(f.timeline.tracks.count == 3)
        for _ in 0..<6 { f.send("undo") }
        #expect(f.timeline.tracks.count == 3 && f.engine.editState.undoActionName == nil)
    }

    @Test func timelinesCreateDuplicateRenameCloseAndDelete() throws {
        var f = try Fixture()
        defer { f.remove() }
        let created = f.send("newTimeline")
        let newId = try #require(created.timelineId)
        #expect(created.project?.activeTimelineId == newId && created.project?.openTimelineIds == [f.timelineId, newId])
        let copy = try #require(f.send("duplicateTimeline", ["targetId": f.timelineId]).timelineId)
        #expect(f.engine.file!.timelines.first { $0.id == copy }?.name == "Main copy")
        f.send("renameTimeline", ["targetId": copy, "name": "Short"])
        #expect(f.engine.file!.timelines.first { $0.id == copy }?.name == "Short")
        let closed = f.send("closeTimelineTab", ["targetId": copy])
        #expect(closed.project?.openTimelineIds == [f.timelineId, newId] && closed.project?.activeTimelineId == newId)
        let deleted = f.send("deleteTimeline", ["targetId": newId])
        #expect(deleted.project?.timelines.count == 2 && deleted.timelineId == f.timelineId)
        f.send("undo")
        #expect(f.engine.file!.timelines.count == 3)
    }

    @Test func nestClipsMakesAChildTimelineWithLinkedCarriers() throws {
        var f = try Fixture()
        defer { f.remove() }
        let nested = f.send("nestClips", ["clipIds": ["v2", "a2"]])
        #expect(nested.ok, "\(nested.message ?? "")")
        let carriers = try #require(nested.clipIds)
        #expect(carriers.count == 2)
        let child = try #require(f.engine.file!.timelines.first { $0.name == "Nest 1" })
        #expect(f.timeline.tracks.flatMap(\.clips).filter { $0.mediaRef == child.id }.count == 2)
        #expect(nested.project?.openTimelineIds.contains(child.id) == true)
        let refused = f.send("nestTimeline", ["targetId": f.timelineId, "frame": 0])
        #expect(!refused.ok)
        let other = try #require(f.send("newTimeline").timelineId)
        let placed = f.engine.handle(line: Fixture.line(["id": 3, "command": "nestTimeline", "timelineId": other, "targetId": child.id, "frame": 10]))
        #expect(placed.ok, "\(placed.message ?? "")")
        let host = f.engine.file!.timelines.first { $0.id == other }!
        #expect(host.tracks.flatMap(\.clips).filter { $0.sourceClipType == .sequence }.map(\.startFrame) == [10, 10])
    }

    @Test func rippleTrimRollAndSlipPreviewMatchTheCommit() throws {
        var f = try Fixture()
        defer { f.remove() }
        let preview = f.send("rippleTrim", ["clipId": "v1", "edge": "right", "deltaFrames": -20, "preview": true])
        #expect(f.clip("v2")?.startFrame == 60)
        let previewed = preview.previewTimeline?.tracks[1].clips.map(\.startFrame)
        f.send("rippleTrim", ["clipId": "v1", "edge": "right", "deltaFrames": -20])
        #expect(f.timeline.tracks[1].clips.map(\.startFrame) == previewed)
        #expect(f.clip("v2")?.startFrame == 40 && f.clip("a2")?.startFrame == 40 && f.engine.editState.undoActionName == "Ripple Trim")
        f.send("undo")

        let roll = f.send("roll", ["clipId": "v1", "deltaFrames": 500])
        #expect(roll.deltaFrames == 59)
        #expect(f.clip("v1")?.endFrame == 119 && f.clip("v2")?.startFrame == 119 && f.clip("a2")?.startFrame == 119)
        f.send("undo")

        let slip = f.send("slip", ["clipId": "v1", "deltaFrames": 10, "preview": true])
        #expect(slip.slipPreview?.deltaFrames == 10 && slip.slipPreview?.inSeconds == 20.0 / 30)
        #expect(f.clip("v1")?.trimStartFrame == 30)
        f.send("slip", ["clipId": "v1", "deltaFrames": 10])
        #expect(f.clip("v1")?.trimStartFrame == 20 && f.clip("a1")?.trimStartFrame == 20 && f.clip("v1")?.startFrame == 0)
        #expect(!f.send("slip", ["clipId": "t", "deltaFrames": 3]).ok)
    }

    @Test func altDragDuplicatesAndNewTrackDropInsertsATrack() throws {
        var f = try Fixture()
        defer { f.remove() }
        let dup = f.send("moveClips", ["clipIds": ["v1", "a1"], "leadClipId": "v1", "deltaFrames": 200, "duplicate": true])
        #expect(dup.ok && dup.clipIds?.count == 2 && f.engine.editState.undoActionName == "Duplicate Clips")
        #expect(f.clip("v1")?.startFrame == 0 && f.timeline.tracks[1].clips.map(\.startFrame) == [0, 60, 200])
        f.send("undo")
        let moved = f.send("moveClips", ["clipIds": ["v2", "a2"], "leadClipId": "v2", "deltaFrames": 0, "newTrackAt": 0])
        #expect(moved.ok, "\(moved.message ?? "")")
        #expect(f.timeline.tracks.count == 4 && f.timeline.tracks[0].clips.map(\.id) == ["v2"])
        #expect(f.clip("a2")?.startFrame == 60 && f.engine.editState.undoActionName == "Move Clip to New Track")
    }

    @Test func rippleDeleteGapRangeLiftAndRangeRipple() throws {
        var f = try Fixture()
        defer { f.remove() }
        f.send("rippleDelete", ["clipIds": ["v1", "a1"]])
        #expect(f.clip("v2")?.startFrame == 0 && f.clip("a2")?.startFrame == 0)
        f.send("undo")
        let lift = f.send("deleteRange", ["startFrame": 50, "endFrame": 70])
        #expect(lift.ok && f.engine.editState.undoActionName == "Lift")
        #expect(f.clip("v1")?.endFrame == 50 && f.timeline.tracks[1].clips.map(\.startFrame) == [0, 70])
        f.send("undo")
        f.send("deleteRange", ["startFrame": 50, "endFrame": 70, "ripple": true])
        #expect(f.timeline.tracks[1].clips.map(\.startFrame) == [0, 50] && f.timeline.tracks[2].clips.map(\.startFrame) == [0, 50])
        #expect(f.timeline.tracks[1].clips.last?.endFrame == 100)
    }

    @Test func copyCutPasteLinkSpeedSelectForwardAndTrimToPlayhead() throws {
        var f = try Fixture()
        defer { f.remove() }
        let clipboard = try #require(f.send("copyClips", ["clipIds": ["v2", "a2"]]).clipboard)
        let pasted = f.send("paste", ["clipboard": clipboard, "frame": 300])
        #expect(pasted.clipIds?.count == 2 && f.timeline.tracks[1].clips.last?.startFrame == 300 && f.timeline.tracks[2].clips.last?.startFrame == 300)
        let cut = f.send("cutClips", ["clipIds": ["t"]])
        #expect(cut.clipboard != nil && f.clip("t") == nil && f.engine.editState.undoActionName == "Cut")

        f.send("unlinkClips", ["clipIds": ["v1"]])
        #expect(f.clip("v1")?.linkGroupId == nil && f.clip("a1")?.linkGroupId == nil)
        f.send("linkClips", ["clipIds": ["v1", "a1"]])
        #expect(f.clip("v1")?.linkGroupId != nil && f.clip("v1")?.linkGroupId == f.clip("a1")?.linkGroupId)
        #expect(!f.send("linkClips", ["clipIds": ["t"]]).ok)

        f.send("setSpeed", ["clipIds": ["v1"], "speed": 2])
        #expect(f.clip("v1")?.durationFrames == 30 && f.clip("a1")?.durationFrames == 30 && f.clip("v2")?.startFrame == 30)
        #expect(!f.send("setSpeed", ["clipIds": ["v1"], "speed": 0]).ok)

        let forward = Set(f.send("selectForward", ["clipIds": ["v2"], "allTracks": false]).clipIds ?? [])
        #expect(forward == Set(["v2", "a2"] + (pasted.clipIds ?? [])))
        f.send("trimToPlayhead", ["clipIds": ["v2"], "frame": 40, "edge": "left"])
        #expect(f.clip("v2")?.startFrame == 40)
    }

    @Test func decomposeNestPutsTheChildClipsBackAsOneUndoStep() throws {
        var f = try Fixture()
        defer { f.remove() }
        let carriers = try #require(f.send("nestClips", ["clipIds": ["v2", "a2"]]).clipIds)
        let nested = f.timeline
        let steps = f.engine.history.undoStack.count
        let video = try #require(carriers.first { f.clip($0)?.mediaType == .sequence })
        let decomposed = f.send("decomposeNest", ["clipId": video])
        #expect(decomposed.ok && decomposed.message == nil)
        #expect(f.engine.history.undoStack.count == steps + 1 && f.engine.editState.undoActionName == "Decompose Nested Timeline")
        #expect(!f.timeline.tracks.flatMap(\.clips).contains { $0.sourceClipType == .sequence })
        #expect(f.timeline.tracks[1].clips.map(\.startFrame) == [0, 60] && f.timeline.tracks[2].clips.map(\.startFrame) == [0, 60])
        #expect(f.timeline.tracks[1].clips.last?.trimStartFrame == 90)
        #expect(!f.send("decomposeNest", ["clipId": "v1"]).ok)
        f.send("undo")
        #expect(f.timeline == nested)
    }

    @Test func pasteSettingsCopiesTheCopiedClipsLookOntoSameTypeClipsAsOneUndoStep() throws {
        var f = try Fixture()
        defer { f.remove() }
        f.send("setClipProperty", ["clipIds": ["v1"], "frame": 0, "property": "opacity", "value": 0.25])
        let clipboard = try #require(f.send("copyClips", ["clipIds": ["v1", "a1"]]).clipboard)
        let targets = try #require(f.send("clipSettingsTargets", ["clipboard": clipboard, "clipId": "v2", "clipIds": ["a2", "v2", "v1"]]).clipIds)
        #expect(targets == ["v2"])
        let before = f.timeline
        let steps = f.engine.history.undoStack.count
        let pasted = f.send("pasteClipSettings", ["clipboard": clipboard, "clipIds": targets])
        #expect(pasted.ok && f.clip("v2")?.opacity == 0.25 && f.clip("v2")?.startFrame == 60)
        #expect(f.engine.history.undoStack.count == steps + 1 && f.engine.editState.undoActionName == "Paste Clip Settings")
        #expect(f.send("pasteClipSettings", ["clipboard": clipboard, "clipIds": targets]).changed == false)
        #expect(!f.send("pasteClipSettings", ["clipboard": clipboard, "clipIds": ["t"]]).ok)
        f.send("undo")
        #expect(f.timeline == before)
    }

    @Test func rippleDropInsertsMediaAndPushesLaterClipsWithLinkedAudioAsOneUndoStep() throws {
        var f = try Fixture()
        defer { f.remove() }
        let before = f.timeline
        let inserted = f.send("addToTimeline", ["mediaIds": ["a"], "frame": 30, "trackIndex": 1, "ripple": true])
        #expect(inserted.ok && inserted.clipIds?.count == 2, "\(inserted.message ?? "")")
        #expect(f.engine.history.undoStack.count == 1 && f.engine.editState.undoActionName == "Add Clip")
        // The 300-frame insert splits v1/a1 at 30 and pushes their tails and v2/a2 along; the title track isn't sync-locked.
        #expect(f.timeline.tracks[1].clips.map(\.startFrame) == [0, 30, 330, 360])
        #expect(f.timeline.tracks[2].clips.map(\.startFrame) == [0, 30, 330, 360])
        #expect(f.clip("t")?.startFrame == 0 && f.clip("v2")?.startFrame == 360 && f.clip("a2")?.startFrame == 360)
        f.send("undo")
        #expect(f.timeline == before)
        f.send("addToTimeline", ["mediaIds": ["a"], "frame": 30, "trackIndex": 1])
        #expect(f.clip("v2") == nil && f.timeline.tracks[1].clips.map(\.startFrame) == [0, 30])
    }
}
