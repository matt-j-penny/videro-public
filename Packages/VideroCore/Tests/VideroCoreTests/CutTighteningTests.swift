import Foundation
import Testing
import VideroCore

@Suite("tighten_cuts")
struct CutTighteningTests {
    private static func levels(count: Int, loud: Range<Int>) -> [Float] {
        (0..<count).map { loud.contains($0) ? 2 : 0 }
    }

    private static func clip(_ id: String, start: Int, duration: Int, trimStart: Int, media: String = "m") -> Clip {
        Clip(id: id, mediaRef: media, mediaType: .audio, startFrame: start, durationFrames: duration, trimStartFrame: trimStart)
    }

    private func project(_ clips: [Clip]) -> AgentProjectState {
        let timeline = Timeline(name: "Main", fps: 25, tracks: [Track(type: .audio, clips: clips)])
        return AgentProjectState(timeline: timeline, timelines: [timeline], currentFrame: 0, multicamGroups: [],
                                 media: [], manifest: MediaManifest(), ripplesMarkers: true)
    }

    @Test func trimsTheQuietAtEachEditPointToTheHandle() throws {
        let a = Self.clip("a", start: 0, duration: 20, trimStart: 0)
        let b = Self.clip("b", start: 20, duration: 20, trimStart: 100)
        let plan = try #require(CutTightening.plan(
            clips: [a, b],
            loudness: ["a": (0, Self.levels(count: 20, loud: 4..<14)), "b": (20, Self.levels(count: 20, loud: 8..<18))],
            handles: .default, scrapMaximumFrames: 25
        ))
        #expect(plan.ranges == [FrameRange(start: 0, end: 2), FrameRange(start: 16, end: 26)])
        #expect(plan.edgesTrimmed == 3)
    }

    @Test func leavesASplitThatPlaysStraightOnAlone() throws {
        let a = Self.clip("a", start: 0, duration: 20, trimStart: 0)
        let b = Self.clip("b", start: 20, duration: 20, trimStart: 20)
        let plan = try #require(CutTightening.plan(
            clips: [a, b],
            loudness: ["a": (0, Self.levels(count: 20, loud: 4..<14)), "b": (20, Self.levels(count: 20, loud: 8..<18))],
            handles: .default, scrapMaximumFrames: 25
        ))
        #expect(plan.ranges == [FrameRange(start: 0, end: 2)])
    }

    @Test func removesShortSilentScrapsButKeepsLongQuietClips() throws {
        let talk = Self.clip("talk", start: 0, duration: 20, trimStart: 0)
        let scrap = Self.clip("scrap", start: 20, duration: 10, trimStart: 200)
        let hold = Self.clip("hold", start: 30, duration: 40, trimStart: 400)
        let plan = try #require(CutTightening.plan(
            clips: [talk, scrap, hold],
            loudness: [
                "talk": (0, Self.levels(count: 20, loud: 2..<18)),
                "scrap": (20, [Float](repeating: 0, count: 10)),
                "hold": (30, [Float](repeating: 0, count: 40)),
            ],
            handles: .default, scrapMaximumFrames: 25
        ))
        #expect(plan.ranges == [FrameRange(start: 20, end: 30)])
        #expect(plan.scrapClipIds == ["scrap"])
    }

    @Test func keepsDifferentHandlesBeforeAndAfterSpeech() throws {
        let a = Self.clip("a", start: 0, duration: 20, trimStart: 0)
        let b = Self.clip("b", start: 20, duration: 20, trimStart: 100)
        let plan = try #require(CutTightening.plan(
            clips: [a, b],
            loudness: ["a": (0, Self.levels(count: 20, loud: 4..<14)), "b": (20, Self.levels(count: 20, loud: 8..<18))],
            handles: CutHandles(before: 1, after: 4), scrapMaximumFrames: 25
        ))
        #expect(plan.ranges == [FrameRange(start: 0, end: 3), FrameRange(start: 18, end: 27)])
    }

    @Test func removesLongPausesInsideAClipDownToTheHandles() throws {
        let a = Self.clip("a", start: 0, duration: 40, trimStart: 0)
        let levels = (0..<40).map { (2..<10).contains($0) || (30..<38).contains($0) ? Float(2) : 0 }
        let plan = try #require(CutTightening.plan(
            clips: [a], loudness: ["a": (0, levels)],
            handles: CutHandles(before: 1, after: 3), minimumPauseFrames: 10, scrapMaximumFrames: 25
        ))
        #expect(plan.ranges == [FrameRange(start: 0, end: 1), FrameRange(start: 13, end: 29)])
        #expect(plan.pausesRemoved == 1)
    }

    @Test func keepsPausesShorterThanTheMinimumAndInsideMulticamClips() throws {
        var mic = Self.clip("mic", start: 0, duration: 40, trimStart: 0)
        mic.multicamGroupId = "group"
        let plain = Self.clip("plain", start: 40, duration: 40, trimStart: 0, media: "n")
        let levels = (0..<40).map { (0..<10).contains($0) || (30..<40).contains($0) ? Float(2) : 0 }
        let plan = try #require(CutTightening.plan(
            clips: [mic, plain], loudness: ["mic": (0, levels), "plain": (40, levels)],
            handles: .default, minimumPauseFrames: 21, scrapMaximumFrames: 25
        ))
        #expect(plan.pausesRemoved == 0)
    }

    @Test func minimumPauseComesFromTheProfileUnlessOverridden() throws {
        let state = project([Self.clip("a", start: 0, duration: 20, trimStart: 0)])
        #expect(try TightenCutsTools.request(state, [:], defaultMinimumPause: 0.8).minimumPauseSeconds == 0.8)
        #expect(try TightenCutsTools.request(state, ["minimumPauseSeconds": 1.2], defaultMinimumPause: 0.8).minimumPauseSeconds == 1.2)
        #expect(throws: ToolError.self) { try TightenCutsTools.request(state, ["minimumPauseSeconds": 9.0]) }
    }

    @Test func aCoughBetweenPausesIsCutLikeAPause() throws {
        let a = Self.clip("a", start: 0, duration: 40, trimStart: 25)
        let levels = (0..<40).map { (0..<10).contains($0) || (18..<22).contains($0) || (30..<40).contains($0) ? Float(2) : 0 }
        let silenced = VocalNoise.silencing(["a": (0, levels)], clips: [a], fps: 25, noises: ["m": [1.72...1.88]])
        #expect(silenced.found == 1)
        let plan = try #require(CutTightening.plan(
            clips: [a], loudness: silenced.loudness,
            handles: .default, minimumPauseFrames: 10, scrapMaximumFrames: 25
        ))
        #expect(plan.ranges == [FrameRange(start: 12, end: 28)])
    }

    @Test func coughsInMulticamClipsAreLeftAlone() {
        var mic = Self.clip("mic", start: 0, duration: 40, trimStart: 0)
        mic.multicamGroupId = "group"
        let levels = [Float](repeating: 2, count: 40)
        let silenced = VocalNoise.silencing(["mic": (0, levels)], clips: [mic], fps: 25, noises: ["m": [0.2...0.6]])
        #expect(silenced.found == 0)
        #expect(silenced.loudness["mic"]?.frames == levels)
    }

    @Test func handleFramesOverridesTheProfileHandles() throws {
        let state = project([Self.clip("a", start: 0, duration: 20, trimStart: 0)])
        let profile = CutHandles(before: 1, after: 5)
        #expect(try TightenCutsTools.request(state, [:], defaults: profile).handles == profile)
        #expect(try TightenCutsTools.request(state, ["handleFrames": 3], defaults: profile).handles == CutHandles(before: 3, after: 3))
    }

    @Test func flatAudioCannotBeTightened() {
        let a = Self.clip("a", start: 0, duration: 20, trimStart: 0)
        #expect(CutTightening.plan(clips: [a], loudness: ["a": (0, [Float](repeating: 1, count: 20))], handles: .default, scrapMaximumFrames: 25) == nil)
    }

    @Test func tightenRipplesThePlanAsOneEditWithAReceipt() throws {
        let state = project([Self.clip("a", start: 0, duration: 20, trimStart: 0), Self.clip("b", start: 20, duration: 20, trimStart: 100)])
        let request = try TightenCutsTools.request(state, [:])
        let outcome = try TightenCutsTools.tighten(state, request, loudness: [
            "a": (0, Self.levels(count: 20, loud: 4..<14)), "b": (20, Self.levels(count: 20, loud: 8..<18)),
        ])
        guard case .edited(let edit) = outcome else { Issue.record("expected an edit"); return }
        #expect(edit.actionName == "Tighten Cuts (Agent)")
        #expect(edit.extra["handleBeforeFrames"] as? Int == 2 && edit.extra["edgesTrimmed"] as? Int == 3)
        #expect(edit.extra["removedFrames"] as? Int == 12)
        #expect(edit.timeline.tracks[0].clips.map(\.durationFrames) == [14, 14])
    }

    @Test func alreadyTightCutsReportNoChange() throws {
        let state = project([Self.clip("a", start: 0, duration: 20, trimStart: 0)])
        let request = try TightenCutsTools.request(state, ["handleFrames": 4])
        let outcome = try TightenCutsTools.tighten(state, request, loudness: ["a": (0, Self.levels(count: 20, loud: 3..<17))])
        guard case .unchanged(let receipt) = outcome else { Issue.record("expected no change"); return }
        let json = try #require(JSONSerialization.jsonObject(with: Data(receipt.utf8)) as? [String: Any])
        #expect(json["changed"] as? Bool == false && json["removedFrames"] as? Int == 0)
    }

    @Test func rejectsInvalidRequests() {
        let state = project([Self.clip("a", start: 0, duration: 20, trimStart: 0)])
        for args: [String: Any] in [["handleFrames": 13], ["handleFrames": -1], ["handleFrames": 2.5], ["trackIndex": 4], ["persist": true]] {
            #expect(throws: ToolError.self) { try TightenCutsTools.request(state, args) }
        }
    }
}
