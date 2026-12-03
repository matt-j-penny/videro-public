import Foundation
import Testing
@testable import VideroCore

private func noNesting(_: String) -> Timeline? { nil }

private func avPair(start: Int = 0, duration: Int = 50, trimStart: Int = 0, trimEnd: Int = 0, group: String = "g") -> [Track] {
    [
        Track(type: .video, clips: [Clip(id: "v", mediaRef: "m", startFrame: start, durationFrames: duration,
                                         trimStartFrame: trimStart, trimEndFrame: trimEnd, linkGroupId: group)]),
        Track(type: .audio, clips: [Clip(id: "a", mediaRef: "m", mediaType: .audio, startFrame: start, durationFrames: duration,
                                         trimStartFrame: trimStart, trimEndFrame: trimEnd, linkGroupId: group)]),
    ]
}

@Suite("Linking clips")
struct LinkGroupTests {
    @Test func linkingNeedsTwoMediaTypes() {
        var timeline = Timeline(tracks: [Track(type: .video, clips: [
            Clip(id: "x", mediaRef: "m", startFrame: 0, durationFrames: 10),
            Clip(id: "y", mediaRef: "m", startFrame: 10, durationFrames: 10),
        ])])
        #expect(timeline.linkClips(ids: ["x", "y"]) == nil)
    }

    @Test func linkingMergesIntoOneGroupAndUnlinkClearsIt() {
        var timeline = Timeline(tracks: avPair(group: "g"))
        timeline.tracks[1].clips[0].linkGroupId = nil
        #expect(timeline.linkClips(ids: ["v", "a"]) == ["v", "a"])
        #expect(timeline.clip(id: "v")?.linkGroupId == timeline.clip(id: "a")?.linkGroupId)
        #expect(timeline.linkTargets(for: ["v"]) == nil)
        #expect(timeline.unlinkClips(ids: ["v"]) == ["v", "a"])
        #expect(timeline.tracks.flatMap(\.clips).allSatisfy { $0.linkGroupId == nil })
    }
}

@Suite("Slipping clips")
struct SlipTests {
    @Test func slipMovesSourceWithLinkedPartnersAndClampsToHeadroom() {
        var timeline = Timeline(tracks: avPair(trimStart: 10, trimEnd: 40))
        let slipped = timeline.slipClip(id: "v", deltaFrames: 25, propagateToLinked: true, nestedTimeline: noNesting)
        #expect(slipped == ["v", "a"])
        #expect(timeline.tracks.flatMap(\.clips).allSatisfy { $0.trimStartFrame == 0 && $0.trimEndFrame == 50 && $0.startFrame == 0 })
    }

    @Test func slipWithoutHeadroomIsANoOp() {
        let timeline = Timeline(tracks: avPair())
        #expect(timeline.slipEdits(clipId: "v", deltaFrames: 5, propagateToLinked: true, nestedTimeline: noNesting).isEmpty)
    }

    @Test func imageClipsDoNotSlip() {
        let timeline = Timeline(tracks: [Track(type: .video, clips: [
            Clip(id: "i", mediaRef: "m", mediaType: .image, startFrame: 0, durationFrames: 10, trimStartFrame: 10),
        ])])
        #expect(timeline.slipEdits(clipId: "i", deltaFrames: 5, propagateToLinked: true, nestedTimeline: noNesting).isEmpty)
    }
}

@Suite("Ripple editing")
struct RippleEditingTests {
    private func track(_ clips: [(String, Int, Int)], trimEnd: Int = 100, syncLocked: Bool = false) -> Track {
        Track(type: .video, syncLocked: syncLocked,
              clips: clips.map { Clip(id: $0.0, mediaRef: "m", startFrame: $0.1, durationFrames: $0.2, trimEndFrame: trimEnd) })
    }

    @Test func rippleTrimGrowsTheClipAndPushesFollowers() throws {
        let original = Timeline(tracks: [track([("a", 0, 50), ("b", 50, 50)])])
        var timeline = original
        let plan = try #require(original.planRippleTrim(clipId: "a", edge: .right, deltaFrames: 20, propagateToLinked: true, groups: []))
        timeline.applyRippleTrim(plan, leadClipId: "a", ripplingMarkers: true)
        #expect(timeline.clip(id: "a")?.durationFrames == 70)
        #expect(timeline.clip(id: "b")?.startFrame == 70)
    }

    @Test func rippleTrimShrinkStopsAtASyncLockedObstacle() throws {
        let timeline = Timeline(tracks: [
            track([("a", 0, 50), ("b", 50, 50)]),
            track([("c", 0, 45), ("d", 50, 50)], syncLocked: true),
        ])
        let plan = try #require(timeline.planRippleTrim(clipId: "a", edge: .right, deltaFrames: -20, propagateToLinked: true, groups: []))
        #expect(plan.durationDelta == -5)
        #expect(plan.blockedAtFrame == 45)
    }

    @Test func rippleDeleteClosesTheGapOnSyncLockedTracks() {
        var timeline = Timeline(tracks: [
            track([("a", 0, 50), ("b", 50, 50)]),
            track([("c", 100, 20)], syncLocked: true),
        ])
        #expect(timeline.rippleDeleteClips(ids: ["a"], ripplingMarkers: true, groups: []) == .deleted)
        #expect(timeline.clip(id: "a") == nil)
        #expect(timeline.clip(id: "b")?.startFrame == 0)
        #expect(timeline.clip(id: "c")?.startFrame == 50)
    }

    @Test func rippleDeleteGapShiftsTheTrack() throws {
        let original = Timeline(tracks: [track([("a", 0, 20), ("b", 50, 10)])])
        var timeline = original
        let gap = try #require(original.gap(trackIndex: 0, at: 30))
        #expect(gap.range == FrameRange(start: 20, end: 50))
        #expect(timeline.rippleDeleteGap(gap, ripplingMarkers: true, groups: []) == .deleted)
        #expect(timeline.clip(id: "b")?.startFrame == 20)
    }
}

@Suite("Clipboard and duplicates")
struct ClipboardTests {
    @Test func pasteKeepsRelativeLayoutAndRelinksCopiedPairs() {
        var timeline = Timeline(tracks: avPair(start: 10))
        let entries = timeline.clipboardEntries(for: ["v", "a"])
        #expect(entries.map(\.trackOffset) == [0, 1])
        let paste = timeline.pastePlacements(entries, trackIndex: 0, startFrame: 100, resolve: noNesting)
        let ids = timeline.cloneClips(paste.placements)
        #expect(ids.count == 2)
        let copies = ids.compactMap(timeline.clip(id:))
        #expect(copies.allSatisfy { $0.startFrame == 100 })
        #expect(copies[0].linkGroupId != nil && copies[0].linkGroupId == copies[1].linkGroupId && copies[0].linkGroupId != "g")
    }

    @Test func aLoneCopiedMemberIsUnlinked() {
        var timeline = Timeline(tracks: avPair())
        let ids = timeline.cloneClips(timeline.duplicatePlacements([(clipId: "v", toTrack: 0, toFrame: 60)]))
        #expect(timeline.clip(id: ids[0])?.linkGroupId == nil)
    }

    @Test func pasteRefusesANestThatContainsItsHost() {
        let nest = Clip(id: "n", mediaRef: "host", mediaType: .sequence, sourceClipType: .sequence, startFrame: 0, durationFrames: 10)
        let timeline = Timeline(id: "host", tracks: [Track(type: .video, clips: [nest])])
        let paste = timeline.pastePlacements(timeline.clipboardEntries(for: ["n"]), trackIndex: 0, startFrame: 20, resolve: { _ in timeline })
        #expect(paste.placements.isEmpty && paste.refusedNests.map(\.id) == ["n"])
    }
}

@Suite("Timeline collection")
struct TimelineCollectionTests {
    @Test func newTimelinesTakeTheNextFreeNameAndActiveSettings() {
        let active = Timeline(name: "Timeline 1", fps: 25, width: 1080, height: 1920)
        let created = [active].newTimeline(name: nil, matching: active)
        #expect(created.name == "Timeline 2" && created.fps == 25 && created.width == 1080 && created.tracks.isEmpty)
    }

    @Test func duplicatesGetFreshIdsAndACopyName() throws {
        let source = Timeline(id: "t", name: "Edit", tracks: avPair())
        let copy = try #require([source].duplicate(of: "t"))
        #expect(copy.name == "Edit copy" && copy.id != "t")
        #expect(Set(copy.tracks.flatMap(\.clips).map(\.id)).isDisjoint(with: ["v", "a"]))
        let group = copy.tracks.flatMap(\.clips).compactMap(\.linkGroupId)
        #expect(group.count == 2 && group[0] == group[1] && group[0] != "g")
    }

    @Test func nestingReplacesClipsWithLinkedCarriers() throws {
        var timeline = Timeline(tracks: avPair(start: 30))
        let result = timeline.nestClips(ids: ["v", "a"], childName: "Nest 1")
        let nest = try #require(result)
        #expect(nest.child.totalFrames == 50 && nest.child.tracks.count == 2)
        let carriers = timeline.tracks.flatMap(\.clips)
        #expect(Set(carriers.map(\.id)) == nest.carrierIds)
        #expect(carriers.allSatisfy { $0.sourceClipType == .sequence && $0.mediaRef == nest.child.id && $0.startFrame == 30 })
    }

    @Test func decomposingATrimmedNestRestoresTheVisibleChildClipsInPlace() throws {
        var timeline = Timeline(tracks: avPair(start: 30))
        let nested = timeline.nestClips(ids: ["v", "a"], childName: "Nest 1")
        let nest = try #require(nested)
        for id in nest.carrierIds {
            timeline.modifyClip(id: id) { $0.trimStartFrame = 10; $0.durationFrames = 30; $0.startFrame = 100 }
        }
        timeline.modifyClip(id: timeline.tracks[1].clips[0].id) { $0.volume = 0.5 }
        let carrier = try #require(nest.carrierIds.first)

        let decomposed = timeline.decomposeNest(clipId: carrier, resolve: { $0 == nest.child.id ? nest.child : nil })
        let result = try #require(decomposed)
        let clips = timeline.tracks.flatMap(\.clips)
        #expect(Set(clips.map(\.id)) == Set(result.clipIds) && clips.count == 2)
        #expect(clips.allSatisfy { $0.mediaRef == "m" && $0.startFrame == 100 && $0.durationFrames == 30 && $0.trimStartFrame == 10 })
        #expect(clips[0].linkGroupId != nil && clips[0].linkGroupId == clips[1].linkGroupId && clips[0].linkGroupId != "g")
        #expect(timeline.tracks.map(\.type) == [.video, .audio] && timeline.tracks[1].clips[0].volume == 0.5)
        #expect(!result.discardedCarrierSettings)
    }

    @Test func decomposingReportsADroppedCarrierLookAndRefusesOrdinaryClips() throws {
        var timeline = Timeline(tracks: avPair())
        #expect(timeline.decomposeNest(clipId: "v", resolve: noNesting) == nil)
        let nested = timeline.nestClips(ids: ["v", "a"], childName: "Nest 1")
        let nest = try #require(nested)
        let video = try #require(timeline.tracks[0].clips.first)
        timeline.modifyClip(id: video.id) { $0.opacity = 0.5 }
        let result = timeline.decomposeNest(clipId: video.id, resolve: { _ in nest.child })
        #expect(result?.discardedCarrierSettings == true)
    }

    @Test func pasteSettingsTakesTheOnlyCopiedClipOfATypeAndSkipsItself() throws {
        let timeline = Timeline(tracks: avPair() + [Track(type: .video, clips: [Clip(id: "w", mediaRef: "m", startFrame: 60, durationFrames: 10)])])
        let entries = timeline.clipboardEntries(for: ["v", "a"])
        let source = try #require(entries.settingsSource(for: .video))
        #expect(timeline.clipSettingsTargets(in: ["v", "a", "w"], from: source) == ["w"])
        #expect(timeline.clipboardEntries(for: ["v", "w"]).settingsSource(for: .video) == nil)
    }

    @Test func selectForwardOnTrackIncludesLinkedPartners() {
        let timeline = Timeline(tracks: [
            Track(type: .video, clips: [
                Clip(id: "early", mediaRef: "m", startFrame: 0, durationFrames: 10),
                Clip(id: "v", mediaRef: "m", startFrame: 10, durationFrames: 10, linkGroupId: "g"),
            ]),
            Track(type: .audio, clips: [Clip(id: "a", mediaRef: "m", mediaType: .audio, startFrame: 10, durationFrames: 10, linkGroupId: "g")]),
        ])
        #expect(timeline.forwardSelection(from: "v", allTracks: false) == ["v", "a"])
        #expect(timeline.forwardSelectionAnchor(in: ["v", "early"]) == "early")
    }
}

@Suite("Retiming")
struct RetimingTests {
    @Test func doublingSpeedHalvesLengthAndPullsTheButtedNeighbour() {
        var timeline = Timeline(tracks: [Track(type: .video, clips: [
            Clip(id: "a", mediaRef: "m", startFrame: 0, durationFrames: 100),
            Clip(id: "b", mediaRef: "m", startFrame: 100, durationFrames: 20),
        ])])
        #expect(timeline.setSpeed(2, clipIds: ["a"]) == ["a"])
        #expect(timeline.clip(id: "a")?.durationFrames == 50)
        #expect(timeline.clip(id: "b")?.startFrame == 50)
    }

    @Test func multicamClipsRefuseSpeedChanges() {
        var clip = Clip(id: "a", mediaRef: "m", startFrame: 0, durationFrames: 100)
        clip.multicamGroupId = "mc"
        var timeline = Timeline(tracks: [Track(type: .video, clips: [clip])])
        #expect(timeline.setSpeed(2, clipIds: ["a"]).isEmpty)
        #expect(timeline.retimeRefusal(clipIds: ["a"]) != nil)
    }
}

@Suite("Rolling a cut")
struct RollEditTests {
    private func pair(leftTrimEnd: Int = 20, rightTrimStart: Int = 20) -> Timeline {
        Timeline(tracks: [Track(type: .video, clips: [
            Clip(id: "l", mediaRef: "m", startFrame: 0, durationFrames: 50, trimStartFrame: 0, trimEndFrame: leftTrimEnd),
            Clip(id: "r", mediaRef: "n", startFrame: 50, durationFrames: 50, trimStartFrame: rightTrimStart, trimEndFrame: 0),
            Clip(id: "after", mediaRef: "o", startFrame: 100, durationFrames: 10),
        ])])
    }

    @Test func rollMovesTheCutAndNothingElse() {
        var timeline = pair()
        #expect(timeline.rollPartner(ofClip: "l") == "r")
        let roll = timeline.rollEdits(leftClipId: "l", rightClipId: "r", deltaFrames: 8, propagateToLinked: true, nestedTimeline: noNesting)
        #expect(roll.deltaFrames == 8)
        timeline.applyRoll(roll.edits)
        #expect(timeline.clip(id: "l")?.endFrame == 58 && timeline.clip(id: "l")?.trimEndFrame == 12)
        #expect(timeline.clip(id: "r")?.startFrame == 58 && timeline.clip(id: "r")?.endFrame == 100)
        #expect(timeline.clip(id: "r")?.trimStartFrame == 28)
        #expect(timeline.clip(id: "after")?.startFrame == 100)
    }

    @Test func rollIsCappedByTheTighterSide() {
        let timeline = pair(leftTrimEnd: 5, rightTrimStart: 3)
        let roll = { (left: String, right: String, delta: Int) in
            timeline.rollEdits(leftClipId: left, rightClipId: right, deltaFrames: delta, propagateToLinked: true, nestedTimeline: noNesting)
        }
        #expect(roll("l", "r", 30).deltaFrames == 5)
        #expect(roll("l", "r", -30).deltaFrames == -3)
        #expect(roll("l", "after", 4).edits.isEmpty)
    }
}

@Suite("Moving clips to a new track")
struct NewTrackMoveTests {
    @Test func leadRowHopsAndLowerRowsShift() {
        let moves = Timeline.newTrackMoves(
            participants: [(clipId: "v", trackIndex: 0, frame: 10), (clipId: "a", trackIndex: 1, frame: 10), (clipId: "w", trackIndex: 0, frame: 40)],
            frameDelta: -20, leadTrack: 0, newTrackIndex: 1, pinned: ["a"]
        )
        #expect(moves.map(\.clipId) == ["v", "a", "w"])
        #expect(moves.map(\.toTrack) == [1, 2, 1])
        #expect(moves.map(\.toFrame) == [0, 0, 30])
    }
}
