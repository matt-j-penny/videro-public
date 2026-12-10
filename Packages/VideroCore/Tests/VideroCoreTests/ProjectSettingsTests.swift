import Foundation
import Testing
@testable import VideroCore

@Suite("Project settings")
struct ProjectSettingsTests {
    private let portrait = MediaInfo(id: "v", type: .video, durationSeconds: 4, hasAudio: false, sourceWidth: 1080, sourceHeight: 1920, sourceFPS: 24.98)

    @Test func fpsRescalesEveryTimelineWhileTheCanvasRefitsOnlyTheActiveOne() {
        let fitted = Clip(id: "c", mediaRef: "v", mediaType: .video, startFrame: 30, durationFrames: 60,
                          transform: Transform.fitting(sourceWidth: 1080, sourceHeight: 1920, canvasWidth: 1920, canvasHeight: 1080))
        var timelines = [
            Timeline(id: "a", fps: 30, tracks: [Track(type: .video, clips: [fitted])]),
            Timeline(id: "b", fps: 30, tracks: [Track(type: .video, clips: [fitted])]),
        ]
        let scale = timelines.applySettings(TimelineSettings(fps: 60, width: 1080, height: 1920), activeTimelineId: "a") { _ in (1080, 1920) }
        #expect(scale == 2)
        #expect(timelines.map(\.fps) == [60, 60] && timelines.allSatisfy(\.settingsConfigured))
        #expect(timelines.map { $0.tracks[0].clips[0].startFrame } == [60, 60])
        #expect(timelines[0].tracks[0].clips[0].transform == Transform() && timelines[1].width == 1920)
    }

    @Test(arguments: [
        (false, true, SettingsAdoption.configure(TimelineSettings(fps: 30, width: 1080, height: 1920))),
        (true, true, .mismatch(TimelineSettings(fps: 30, width: 1080, height: 1920))),
        (true, false, .keep),
    ])
    func placingVideoAdoptsItsCanvas(configured: Bool, empty: Bool, expected: SettingsAdoption) {
        let clips = empty ? [] : [Clip(mediaRef: "x", mediaType: .video, startFrame: 0, durationFrames: 10)]
        let timeline = Timeline(settingsConfigured: configured, tracks: [Track(type: .video, clips: clips)])
        #expect(SettingsAdoption.forPlacing([portrait], on: timeline, timelines: [timeline], adoptFPS: false) == expected)
    }

    @Test func adoptingFPSRoundsTheSourceRateOnlyWhenEveryTimelineIsEmpty() {
        let timeline = Timeline(tracks: [Track(type: .video)])
        #expect(SettingsAdoption.forPlacing([portrait], on: timeline, timelines: [timeline], adoptFPS: true)
            == .configure(TimelineSettings(fps: 25, width: 1080, height: 1920)))
        let unusable = MediaInfo(id: "u", type: .video, durationSeconds: 1, hasAudio: false, sourceFPS: 0.2)
        #expect(unusable.roundedFPS == nil)
    }

    @Test(arguments: [
        (10.083, 1.0 / 150, nil),
        (24.99, 0.0317, 24.99),
        (29.97, 1.0 / 29.97, 29.97),
        (30, 0, 30),
        (0, 1.0 / 30, nil),
    ] as [(Double, Double, Double?)])
    func variableRateTracksHaveNoConstantFrameRate(averageFPS: Double, shortestFrameSeconds: Double, expected: Double?) {
        #expect(SourceFrameRate.constant(averageFPS: averageFPS, shortestFrameSeconds: shortestFrameSeconds) == expected)
    }
}

@Suite("Track and nesting rules")
struct TrackRulesTests {
    @Test func reorderingStaysInsideTheTracksZone() {
        var timeline = Timeline(tracks: [Track(id: "v1", type: .video), Track(id: "v2", type: .video), Track(id: "a1", type: .audio)])
        timeline.reorderTrack(id: "v1", toward: 2)
        #expect(timeline.tracks.map(\.id) == ["v2", "v1", "a1"])
        timeline.reorderTrack(id: "a1", toward: 0)
        #expect(timeline.tracks.map(\.id) == ["v2", "v1", "a1"])
    }

    @Test func nestingRefusesEmptyTimelinesAndCycles() {
        let empty = Timeline(id: "e", name: "Empty")
        let host = Timeline(id: "h", name: "Host", tracks: [Track(type: .video, clips: [Clip(mediaRef: "x", startFrame: 0, durationFrames: 10)])])
        let child = Timeline(id: "c", name: "Child", tracks: [Track(type: .video, clips: [
            Clip(mediaRef: "h", mediaType: .sequence, sourceClipType: .sequence, startFrame: 0, durationFrames: 10),
        ])])
        let all = [empty, host, child]
        let resolve = { (id: String) in all.first { $0.id == id } }
        #expect(host.nestRefusal(for: empty, resolve: resolve) == "\"Empty\" is empty. Add clips before nesting it.")
        #expect(host.nestRefusal(for: child, resolve: resolve) == "Can't nest \"Child\" — it would contain itself.")
        #expect(child.nestRefusal(for: host, resolve: resolve) == nil)
    }

    @Test func rippleInsertSplitsAStraddlingClipAndPushesItsRightHalf() {
        var timeline = Timeline(tracks: [Track(type: .audio, clips: [Clip(id: "a", mediaRef: "m", mediaType: .audio, startFrame: 0, durationFrames: 100)])])
        let sound = MediaInfo(id: "s", type: .audio, durationSeconds: 10, hasAudio: true)
        guard case .inserted(let ids) = timeline.rippleInsertClips(
            [RippleInsertSpec(media: sound, durationFrames: 20)], trackIndex: 0, atFrame: 40, ripplingMarkers: true, multicamGroups: []
        ) else { Issue.record("refused"); return }
        #expect(ids.count == 1)
        #expect(timeline.tracks[0].clips.map(\.startFrame) == [0, 40, 60] && timeline.totalFrames == 120)
    }
}
