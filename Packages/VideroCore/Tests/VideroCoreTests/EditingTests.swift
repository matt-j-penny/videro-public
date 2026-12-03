import Foundation
import Testing
@testable import VideroCore

@Suite("Splitting clips")
struct SplittingTests {
    @Test func splitDividesTimeAndSourceAndClearsInnerFades() throws {
        let clip = Clip(id: "c", mediaRef: "m", startFrame: 100, durationFrames: 60, trimStartFrame: 10, trimEndFrame: 5,
                        speed: 2, fadeInFrames: 8, fadeOutFrames: 8)
        let (left, right) = try #require(clip.splitHalves(atFrame: 120))
        #expect(left.id == "c" && right.id != "c")
        #expect((left.startFrame, left.durationFrames, left.trimStartFrame, left.trimEndFrame) == (100, 20, 10, 5 + 80))
        #expect((right.startFrame, right.durationFrames, right.trimStartFrame, right.trimEndFrame) == (120, 40, 10 + 40, 5))
        #expect(left.fadeInFrames == 8 && left.fadeOutFrames == 0 && right.fadeInFrames == 0 && right.fadeOutFrames == 8)
    }

    @Test(arguments: [100, 160, 99, 200])
    func splitOutsideTheClipInteriorDoesNothing(frame: Int) {
        let clip = Clip(mediaRef: "m", startFrame: 100, durationFrames: 60)
        #expect(clip.splitHalves(atFrame: frame) == nil)
    }

    @Test func splittingALinkedClipSplitsItsPartnersIntoANewGroup() {
        let video = Clip(id: "v", mediaRef: "m", startFrame: 0, durationFrames: 100, linkGroupId: "g")
        let audio = Clip(id: "a", mediaRef: "m", mediaType: .audio, startFrame: 0, durationFrames: 100, linkGroupId: "g")
        var timeline = Timeline(tracks: [Track(type: .video, clips: [video]), Track(type: .audio, clips: [audio])])

        let rights = timeline.splitClips(at: [(trackIndex: 0, atFrame: 40)])

        #expect(rights.count == 2)
        #expect(timeline.tracks.map { $0.clips.map(\.startFrame) } == [[0, 40], [0, 40]])
        #expect(timeline.tracks.map { $0.clips[0].linkGroupId } == ["g", "g"])
        let newGroup = timeline.tracks[0].clips[1].linkGroupId
        #expect(newGroup != nil && newGroup != "g" && timeline.tracks[1].clips[1].linkGroupId == newGroup)
    }

    @Test func splittingWhereNoClipIsUnderTheFrameChangesNothing() {
        let original = Timeline(tracks: [Track(type: .video, clips: [Clip(mediaRef: "m", startFrame: 0, durationFrames: 10)])])
        var timeline = original
        let rights = timeline.splitClips(at: [(trackIndex: 0, atFrame: 20), (trackIndex: 5, atFrame: 5)])
        #expect(rights.isEmpty)
        #expect(timeline == original)
    }
}

@Suite("Removing clips")
struct RemovingTests {
    @Test func removesClipsAndPrunesEmptyTracks() {
        var timeline = Timeline(tracks: [
            Track(type: .video, clips: [Clip(id: "a", mediaRef: "m", startFrame: 0, durationFrames: 10)]),
            Track(type: .video, clips: [Clip(id: "b", mediaRef: "m", startFrame: 0, durationFrames: 10),
                                        Clip(id: "c", mediaRef: "m", startFrame: 10, durationFrames: 10)]),
        ])
        let removed = timeline.removeClips(ids: ["a", "b"])
        #expect(removed == 2)
        #expect(timeline.tracks.map { $0.clips.map(\.id) } == [["c"]])
    }

    @Test func removingUnknownIdsChangesNothing() {
        let original = Timeline(tracks: [Track(type: .video)])
        var timeline = original
        let removed = timeline.removeClips(ids: ["missing"])
        #expect(removed == 0)
        #expect(timeline == original)
    }
}

@Suite("Edit history")
struct EditHistoryTests {
    private func timelines(_ name: String) -> EditHistory.Snapshot {
        EditHistory.Snapshot(timelines: [Timeline(id: "t", name: name)], manifest: MediaManifest())
    }

    @Test func undoAndRedoWalkTheSnapshots() {
        var history = EditHistory()
        history.record("Split Clip", timelineId: "t", before: timelines("a"), after: timelines("b"))
        history.record("Remove Clip", timelineId: "t", before: timelines("b"), after: timelines("c"))
        #expect(history.undoActionName == "Remove Clip")
        let first = history.undo(), second = history.undo(), third = history.undo()
        #expect(first?.before.timelines.first?.name == "b" && second?.before.timelines.first?.name == "a" && third == nil)
        #expect(history.redoActionName == "Split Clip")
        let redone = history.redo()
        #expect(redone?.after.timelines.first?.name == "b" && redone?.timelineId == "t")
    }

    @Test func unchangedEditsAreNotRecorded() {
        var history = EditHistory()
        let recorded = history.record("Split Clip", timelineId: "t", before: timelines("a"), after: timelines("a"))
        #expect(!recorded)
        #expect(history.undoActionName == nil)
    }

    @Test func aNewEditClearsRedo() {
        var history = EditHistory()
        history.record("One", timelineId: "t", before: timelines("a"), after: timelines("b"))
        _ = history.undo()
        history.record("Two", timelineId: "t", before: timelines("a"), after: timelines("c"))
        #expect(history.redoActionName == nil)
    }

    @Test func aMediaLibraryChangeIsRecorded() {
        var history = EditHistory()
        var after = timelines("a")
        after.manifest.folders.append(MediaFolder(name: "B-roll"))
        let recorded = history.record("New Folder", timelineId: "t", before: timelines("a"), after: after)
        #expect(recorded)
        let undone = history.undo()
        #expect(undone?.before.manifest.folders.isEmpty == true)
    }

    @Test func keepsOnlyTheNewestEntriesUpToTheLimit() {
        var history = EditHistory(limit: 2)
        for i in 0..<5 { history.record("\(i)", timelineId: "t", before: timelines("\(i)"), after: timelines("\(i + 1)")) }
        #expect(history.undoStack.map(\.actionName) == ["3", "4"])
    }
}

@Suite("Audio mix")
struct AudioMixTests {
    @Test func audioLanesSkipMutedTracksOverlapsAndEmptyClips() {
        let clips = [
            Clip(id: "b", mediaRef: "m", mediaType: .audio, startFrame: 50, durationFrames: 50),
            Clip(id: "a", mediaRef: "m", mediaType: .audio, startFrame: 0, durationFrames: 60),
            Clip(id: "z", mediaRef: "m", mediaType: .audio, startFrame: 120, durationFrames: 0),
            Clip(id: "c", mediaRef: "m", mediaType: .audio, startFrame: 130, durationFrames: 10),
        ]
        #expect(Track(type: .audio, clips: clips).audioLane.map(\.id) == ["a", "c"])
        #expect(!Track(type: .audio, muted: true).mixesAudio)
        #expect(!Track(type: .video).mixesAudio)
    }
}
