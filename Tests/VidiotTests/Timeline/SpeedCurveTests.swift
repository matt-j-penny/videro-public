import Foundation
import Testing
@testable import Vidiot

@Suite("SpeedCurve")
struct SpeedCurveTests {
    private func curve(_ pairs: [(Double, Double)]) -> SpeedCurve? {
        SpeedCurve(points: pairs.map { .init(position: $0.0, factor: $0.1) })
    }

    @Test func constantSpeedIsNotACurve() {
        #expect(curve([(0, 2), (1, 2)]) == nil)
        #expect(curve([]) == nil)
        #expect(curve([(0.5, 3)]) == nil)
    }

    @Test func averageSpeedIsAlwaysOne() throws {
        for preset in SpeedCurve.Preset.allCases {
            let c = preset.curve
            let samples = (0..<2000).map { c.multiplier(at: (Double($0) + 0.5) / 2000) }
            #expect(abs(samples.reduce(0, +) / 2000 - 1) < 0.001, "\(preset)")
            #expect(c.sourceFraction(at: 0) == 0)
            #expect(c.sourceFraction(at: 1) == 1)
        }
    }

    @Test func rampUpPlaysLessSourceEarlyAndMoreLate() throws {
        let c = try #require(curve([(0, 1), (1, 3)]))
        #expect(c.multiplier(at: 0) < 1)
        #expect(c.multiplier(at: 1) > 1)
        #expect(abs(c.multiplier(at: 1) / c.multiplier(at: 0) - 3) < 0.0001)
        #expect(c.sourceFraction(at: 0.5) < 0.5)
        // Area under a line from 1 to 3 is 2; by the midpoint it is 0.75.
        #expect(abs(c.sourceFraction(at: 0.5) - 0.375) < 0.0001)
    }

    @Test func sourceAndClipFractionsAreInverses() {
        let c = SpeedCurve.Preset.slowMiddle.curve
        for u in stride(from: 0.0, through: 1.0, by: 0.05) {
            #expect(abs(c.clipFraction(atSourceFraction: c.sourceFraction(at: u)) - u) < 0.0001)
        }
    }

    @Test func onlyRatiosBetweenPointsMatter() throws {
        let a = try #require(curve([(0, 1), (1, 4)]))
        let b = try #require(curve([(0, 2), (1, 8)]))
        #expect(abs(a.sourceFraction(at: 0.3) - b.sourceFraction(at: 0.3)) < 0.000001)
    }

    @Test func slicesPlayTheSameSourceAsTheWhole() throws {
        let c = SpeedCurve.Preset.fastMiddle.curve
        let cut = 0.4
        let left = try #require(c.slice(from: 0, to: cut))
        let right = try #require(c.slice(from: cut, to: 1))
        // A quarter of the way through the left half is a tenth of the way through the whole.
        #expect(abs(left.sourceFraction(at: 0.25) * c.sourceFraction(at: cut) - c.sourceFraction(at: 0.1)) < 0.0001)
        let rightShare = 1 - c.sourceFraction(at: cut)
        #expect(abs(c.sourceFraction(at: cut) + right.sourceFraction(at: 0.5) * rightShare - c.sourceFraction(at: 0.7)) < 0.0001)
    }

    @Test func savesAndLoads() throws {
        let c = SpeedCurve.Preset.rampDown.curve
        #expect(try JSONDecoder().decode(SpeedCurve.self, from: JSONEncoder().encode(c)) == c)
        var clip = Fixtures.clip(start: 0, duration: 90, speed: 1.5)
        clip.speedCurve = c
        #expect(try JSONDecoder().decode(Clip.self, from: JSONEncoder().encode(clip)).speedCurve == c)
    }

    @Test func rampedClipStillConsumesTheSameSource() {
        var clip = Fixtures.clip(start: 10, duration: 100, trimStart: 30, speed: 2)
        clip.speedCurve = SpeedCurve.Preset.rampUp.curve
        #expect(clip.sourceFramesPlayed(atTimelineOffset: 0) == 0)
        #expect(abs(clip.sourceFramesPlayed(atTimelineOffset: 100) - 200) < 0.0001)
        #expect(clip.sourceFramesPlayed(atTimelineOffset: 50) < 100)
        #expect(abs(clip.timelineOffset(atSourceFramesPlayed: clip.sourceFramesPlayed(atTimelineOffset: 37)) - 37) < 0.01)
    }

    @Test func sourceTimeMapsThroughTheRamp() throws {
        var clip = Fixtures.clip(start: 0, duration: 120, speed: 1)
        let flat = try #require(clip.timelineFrame(sourceSeconds: 1, fps: 30))
        clip.speedCurve = SpeedCurve.Preset.rampUp.curve
        let ramped = try #require(clip.timelineFrame(sourceSeconds: 1, fps: 30))
        #expect(flat == 30)
        // The clip starts slow, so one second of source takes longer than one second to arrive.
        #expect(ramped > 40)
    }

    @Test func splittingARampedClipKeepsEverySourceFrameAndBothShapes() throws {
        var clip = Fixtures.clip(start: 0, duration: 100, trimStart: 20, trimEnd: 40, speed: 2)
        clip.speedCurve = SpeedCurve.Preset.rampUp.curve
        let (left, right) = try #require(EditorViewModel.splitValues(of: clip, atFrame: 40))
        #expect(left.durationFrames == 40)
        #expect(right.durationFrames == 60)
        #expect(left.sourceFramesConsumed + right.sourceFramesConsumed == 200)
        #expect(right.trimStartFrame == 20 + left.sourceFramesConsumed)
        #expect(left.trimEndFrame == 40 + right.sourceFramesConsumed)
        #expect(left.speed < right.speed)
        #expect(left.speedCurve != nil)
        #expect(right.speedCurve != nil)
        // The frame just before the cut plays the same source frame it did before the split.
        let before = clip.sourceFramesPlayed(atTimelineOffset: 39)
        #expect(abs(left.sourceFramesPlayed(atTimelineOffset: 39) - before) < 0.6)
    }

    @Test func rampSegmentsCoverTheClipWithoutGaps() {
        let short = CompositionBuilder.rampSegmentBoundaries(durationFrames: 10)
        #expect(short == [0, 3, 6, 9, 10])
        let long = CompositionBuilder.rampSegmentBoundaries(durationFrames: 100_000)
        #expect(long.first == 0)
        #expect(long.last == 100_000)
        #expect(long.count <= CompositionBuilder.maxRampSegments + 1)
        #expect(zip(long, long.dropFirst()).allSatisfy { $0 < $1 })
    }
}

@Suite("set_speed_ramp tool")
@MainActor
struct SetSpeedRampToolTests {
    @Test func rampsTheClipAndItsLinkedPartner() async {
        var video = Fixtures.clip(id: "v", start: 0, duration: 90)
        var audio = Fixtures.clip(id: "a", mediaType: .audio, start: 0, duration: 90)
        video.linkGroupId = "g"
        audio.linkGroupId = "g"
        let h = ToolHarness(timeline: Fixtures.timeline(tracks: [
            Fixtures.videoTrack(clips: [video]), Fixtures.audioTrack(clips: [audio]),
        ]))
        let result = await h.runRaw("set_speed_ramp", args: ["clipIds": ["v"], "points": [[0, 1], [1, 4]]])
        #expect(result.isError == false, "\(ToolHarness.textOf(result))")
        #expect(h.editor.clipFor(id: "v")?.speedCurve != nil)
        #expect(h.editor.clipFor(id: "a")?.speedCurve == h.editor.clipFor(id: "v")?.speedCurve)
        #expect(h.editor.clipFor(id: "v")?.durationFrames == 90)

        let cleared = await h.runRaw("set_speed_ramp", args: ["clipIds": ["v"], "points": [Any]()])
        #expect(cleared.isError == false)
        #expect(h.editor.clipFor(id: "v")?.speedCurve == nil)
        #expect(h.editor.clipFor(id: "a")?.speedCurve == nil)
    }

    @Test func refusesPointsThatAreNotARamp() async {
        let h = ToolHarness(timeline: Fixtures.timeline(tracks: [
            Fixtures.videoTrack(clips: [Fixtures.clip(id: "v", start: 0, duration: 90)]),
        ]))
        let flat = await h.runRaw("set_speed_ramp", args: ["clipIds": ["v"], "points": [[0, 2], [1, 2]]])
        #expect(flat.isError == true)
        let bad = await h.runRaw("set_speed_ramp", args: ["clipIds": ["v"], "points": [[0, 1], [2, 4]]])
        #expect(bad.isError == true)
        #expect(h.editor.clipFor(id: "v")?.speedCurve == nil)
    }
}
