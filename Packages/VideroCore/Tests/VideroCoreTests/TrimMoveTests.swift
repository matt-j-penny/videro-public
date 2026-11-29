import Foundation
import Testing
@testable import VideroCore

private func noNesting(_: String) -> Timeline? { nil }

@Suite("Trimming clips")
struct TrimmingTests {
    @Test func linkedClipsShareTheTightestDelta() {
        let video = Clip(id: "v", mediaRef: "m", startFrame: 100, durationFrames: 50, trimStartFrame: 30, linkGroupId: "g")
        let audio = Clip(id: "a", mediaRef: "m", mediaType: .audio, startFrame: 100, durationFrames: 50, trimStartFrame: 10, linkGroupId: "g")
        let timeline = Timeline(tracks: [Track(type: .video, clips: [video]), Track(type: .audio, clips: [audio])])

        let edits = timeline.trimEdits(clipId: "v", edge: .left, deltaFrames: -25, propagateToLinked: true, nestedTimeline: noNesting)

        #expect(edits.map(\.clipId) == ["v", "a"])
        #expect(edits.map(\.trimStartFrame) == [20, 0])
    }

    @Test func withoutLinkingOnlyTheLeadTrims() {
        let video = Clip(id: "v", mediaRef: "m", startFrame: 0, durationFrames: 50, trimEndFrame: 40, linkGroupId: "g")
        let audio = Clip(id: "a", mediaRef: "m", mediaType: .audio, startFrame: 0, durationFrames: 50, linkGroupId: "g")
        let timeline = Timeline(tracks: [Track(type: .video, clips: [video]), Track(type: .audio, clips: [audio])])
        let edits = timeline.trimEdits(clipId: "v", edge: .right, deltaFrames: 20, propagateToLinked: false, nestedTimeline: noNesting)
        #expect(edits.map(\.clipId) == ["v"] && edits[0].trimEndFrame == 20)
    }

    @Test(arguments: [(TrimEdge.left, 60, 49), (TrimEdge.right, -60, -49)])
    func aTrimNeverRemovesTheWholeClip(edge: TrimEdge, delta: Int, applied: Int) {
        let clip = Clip(id: "c", mediaRef: "m", startFrame: 0, durationFrames: 50, trimStartFrame: 100, trimEndFrame: 100)
        let timeline = Timeline(tracks: [Track(type: .video, clips: [clip])])
        let edits = timeline.trimEdits(clipId: "c", edge: edge, deltaFrames: delta, propagateToLinked: true, nestedTimeline: noNesting)
        let expected = clip.trimValues(edge: edge, delta: applied)
        #expect(edits.count == 1 && edits[0].trimStartFrame == expected.trimStart && edits[0].trimEndFrame == expected.trimEnd)
    }

    @Test func imageClipsExtendPastTheirSource() {
        let image = Clip(id: "i", mediaRef: "m", mediaType: .image, startFrame: 50, durationFrames: 30)
        let timeline = Timeline(tracks: [Track(type: .video, clips: [image])])
        let edits = timeline.trimEdits(clipId: "i", edge: .left, deltaFrames: -20, propagateToLinked: true, nestedTimeline: noNesting)
        #expect(edits.first?.trimStartFrame == -20)
    }

    @Test func nestedTimelinesTrimToTheChildsLength() {
        var child = Timeline(id: "child")
        child.tracks = [Track(type: .video, clips: [Clip(mediaRef: "m", startFrame: 0, durationFrames: 100)])]
        let nested = Clip(id: "n", mediaRef: "child", mediaType: .sequence, sourceClipType: .sequence,
                          startFrame: 0, durationFrames: 60, trimEndFrame: 40)
        #expect(nested.effectiveTrimEnd(nestedTimeline: { $0 == "child" ? child : nil }) == 40)
        let timeline = Timeline(tracks: [Track(type: .video, clips: [nested])])
        let edits = timeline.trimEdits(clipId: "n", edge: .right, deltaFrames: 90, propagateToLinked: true,
                                       nestedTimeline: { $0 == "child" ? child : nil })
        #expect(edits.first.map { $0.trimEndFrame } == 0)
    }

    @Test func growingOverANeighbourTrimsIt() {
        var timeline = Timeline(tracks: [Track(type: .video, clips: [
            Clip(id: "a", mediaRef: "m", startFrame: 0, durationFrames: 50, trimEndFrame: 100),
            Clip(id: "b", mediaRef: "m", startFrame: 50, durationFrames: 50),
        ])])
        timeline.trimClip(id: "a", trimStartFrame: 0, trimEndFrame: 80)
        #expect(timeline.tracks[0].clips.map { [$0.startFrame, $0.durationFrames] } == [[0, 70], [70, 30]])
    }

    @Test func extraBoundsCapTheDelta() {
        let clip = Clip(id: "c", mediaRef: "m", startFrame: 100, durationFrames: 50, trimStartFrame: 100)
        let timeline = Timeline(tracks: [Track(type: .video, clips: [clip])])
        let edits = timeline.trimEdits(clipId: "c", edge: .left, deltaFrames: -50, propagateToLinked: true,
                                       nestedTimeline: noNesting, extraBounds: { _ in (left: 5, right: 5) })
        #expect(edits.first?.trimStartFrame == 95)
    }
}

@Suite("Moving clips")
struct MovingTests {
    @Test func movingOntoAClipOverwritesTheRange() {
        var timeline = Timeline(tracks: [
            Track(type: .video, clips: [Clip(id: "a", mediaRef: "m", startFrame: 0, durationFrames: 100)]),
            Track(type: .video, clips: [Clip(id: "b", mediaRef: "m", startFrame: 0, durationFrames: 20)]),
        ])
        timeline.applyMoves(timeline.resolvedMoves([(clipId: "b", toTrack: 0, toFrame: 40)]))
        #expect(timeline.tracks.count == 1)
        #expect(timeline.tracks[0].clips.map { [$0.startFrame, $0.durationFrames] } == [[0, 40], [40, 20], [60, 40]])
        #expect(timeline.tracks[0].clips[1].id == "b")
    }

    @Test func incompatibleTracksAndUnknownClipsAreDropped() {
        let timeline = Timeline(tracks: [
            Track(type: .video, clips: [Clip(id: "v", mediaRef: "m", startFrame: 0, durationFrames: 10)]),
            Track(type: .audio, clips: [Clip(id: "a", mediaRef: "m", mediaType: .audio, startFrame: 0, durationFrames: 10)]),
        ])
        let resolved = timeline.resolvedMoves([(clipId: "v", toTrack: 1, toFrame: 5), (clipId: "x", toTrack: 0, toFrame: 5),
                                               (clipId: "a", toTrack: 1, toFrame: -9)])
        #expect(resolved.map(\.clipId) == ["a"] && resolved[0].toFrame == 0)
    }

    @Test func rigidDragsStopAtFrameZeroAndPinnedClipsKeepTheirRow() {
        let moves = Timeline.translationMoves(
            participants: [(clipId: "v", trackIndex: 1, frame: 30), (clipId: "a", trackIndex: 3, frame: 10)],
            frameDelta: -50, trackDelta: -1, pinned: ["a"]
        )
        #expect(moves.map(\.toTrack) == [0, 3])
        #expect(moves.map(\.toFrame) == [20, 0])
    }

    @Test func linkedPartnersAndIncompatibleClipsArePinned() {
        let timeline = Timeline(tracks: [
            Track(type: .video, clips: [Clip(id: "v", mediaRef: "m", startFrame: 0, durationFrames: 10, linkGroupId: "g"),
                                        Clip(id: "w", mediaRef: "m", startFrame: 20, durationFrames: 10)]),
            Track(type: .audio, clips: [Clip(id: "a", mediaRef: "m", mediaType: .audio, startFrame: 0, durationFrames: 10, linkGroupId: "g"),
                                        Clip(id: "b", mediaRef: "m", mediaType: .audio, startFrame: 20, durationFrames: 10)]),
        ])
        #expect(timeline.pinnedCompanionIds(leadClipId: "v", leadTrackType: .video) == ["a", "b"])
    }

    @Test func trackShiftsStepBackUntilEveryMoverFits() {
        let timeline = Timeline(tracks: [Track(type: .video), Track(type: .video), Track(type: .audio)])
        var withClips = timeline
        withClips.tracks[1].clips = [Clip(id: "v", mediaRef: "m", startFrame: 0, durationFrames: 10)]
        #expect(withClips.clampedTrackDelta(movers: [(clipId: "v", originalTrack: 1)], proposed: 1) == 0)
        #expect(withClips.clampedTrackDelta(movers: [(clipId: "v", originalTrack: 1)], proposed: -3) == -1)
    }
}

@Suite("Placing media")
struct PlacingTests {
    private let video = MediaInfo(id: "m", type: .video, durationSeconds: 10, hasAudio: true, sourceWidth: 1080, sourceHeight: 1920)

    @Test func videoWithSoundGetsALinkedAudioClipOnAFreeAudioTrack() {
        var timeline = Timeline(tracks: [Track(type: .video)])
        let ids = timeline.placeClip(media: video, trackIndex: 0, startFrame: 30, durationFrames: 90)
        #expect(ids.count == 2)
        #expect(timeline.tracks.map(\.type) == [.video, .audio])
        let (picture, sound) = (timeline.tracks[0].clips[0], timeline.tracks[1].clips[0])
        #expect(picture.linkGroupId != nil && picture.linkGroupId == sound.linkGroupId)
        #expect(sound.mediaType == .audio && sound.sourceClipType == .video)
        #expect(picture.trimEndFrame == 300 - 90 && sound.trimEndFrame == 300 - 90)
    }

    @Test func portraitMediaIsFittedIntoALandscapeCanvas() {
        let fit = Transform.fitting(sourceWidth: 1080, sourceHeight: 1920, canvasWidth: 1920, canvasHeight: 1080)
        #expect(fit.height == 1 && abs(fit.width - (1080.0 / 1920.0) / (1920.0 / 1080.0)) < 1e-12)
        #expect(Transform.fitting(sourceWidth: 3840, sourceHeight: 2160, canvasWidth: 1920, canvasHeight: 1080) == Transform())
    }

    @Test func tracksKeepVisualAboveAudio() {
        var timeline = Timeline(tracks: [Track(type: .video), Track(type: .audio)])
        #expect(timeline.insertTrack(Track(type: .video), at: 2) == 1)
        #expect(timeline.insertTrack(Track(type: .audio), at: 0) == 2)
        #expect(timeline.tracks.map(\.type) == [.video, .video, .audio, .audio])
    }

    @Test func busyAudioTracksAreSkippedAndANewOneAdded() {
        var timeline = Timeline(tracks: [
            Track(type: .video),
            Track(type: .audio, clips: [Clip(mediaRef: "x", mediaType: .audio, startFrame: 0, durationFrames: 100)]),
        ])
        #expect(timeline.availableAudioTrackIndex(startFrame: 50, duration: 10) == nil)
        #expect(timeline.availableAudioTrackIndex(startFrame: 100, duration: 10) == 1)
        #expect(timeline.resolveOrCreateAudioTrack(startFrame: 50, duration: 10) == 2)
    }

    @Test func imagesAndSilentVideoGetNoAudioPartner() {
        var timeline = Timeline(tracks: [Track(type: .video)])
        let image = MediaInfo(id: "i", type: .image, durationSeconds: 5, hasAudio: false)
        #expect(timeline.placeClip(media: image, trackIndex: 0, startFrame: 0, durationFrames: timeline.clipDurationFrames(for: image)).count == 1)
        #expect(timeline.tracks.count == 1 && timeline.tracks[0].clips[0].durationFrames == 150)
    }
}
