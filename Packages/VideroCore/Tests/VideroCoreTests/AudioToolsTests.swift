import Foundation
import Testing
import VideroCore

@Suite("Speech activity, silence removal and cut checks")
struct AudioToolsTests {
    private func project(_ clips: [Clip], fps: Int = 30) -> AgentProjectState {
        let timeline = Timeline(name: "Main", fps: fps, tracks: [Track(type: .audio, clips: clips)])
        return AgentProjectState(timeline: timeline, timelines: [timeline], currentFrame: 0, multicamGroups: [],
                                 media: [], manifest: MediaManifest(), ripplesMarkers: true)
    }

    private func object(_ json: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    @Test func speechMaskCoversEachSpansCellsAndIgnoresOutOfRangeSpans() {
        let d = SpeechActivity.chunkDuration
        let analysis = SpeechActivity.Analysis(chunkCount: 10, segments: [
            .init(start: 2 * d, end: 4.5 * d), .init(start: -1, end: d), .init(start: 9 * d, end: 1e300), .init(start: .nan, end: 3),
        ])
        #expect(analysis.mask == [true, false, true, true, true, false, false, false, false, true])
    }

    private static func waveform(gap: [Float]) -> [Float] {
        let speech = [Float](repeating: 0.1, count: 10)
        return speech + gap + speech
    }

    static let silentGap = waveform(gap: [Float](repeating: 1, count: 20))
    static let gapWithABlip = waveform(gap: [1, 1, 1, 1, 0.2, 0.2] + [Float](repeating: 1, count: 14))
    static let gapWithMusic = waveform(gap: [Float](repeating: 0.2, count: 20))

    @Test(arguments: [(silentGap, 20), (gapWithABlip, 20), (gapWithMusic, 0)])
    func quietCellsSitWellBelowTheSpeechLevel(waveform: [Float], quietCells: Int) throws {
        let speech = [Bool](repeating: true, count: 10) + [Bool](repeating: false, count: 20) + [Bool](repeating: true, count: 10)
        let mask = try #require(SpeechActivity.quietNonSpeechMask(speech: speech, waveform: waveform))
        #expect(mask.filter { $0 }.count == quietCells)
        #expect(!mask.prefix(10).contains(true))
        #expect(SpeechActivity.quietNonSpeechMask(speech: [], waveform: waveform) == nil)
    }

    @Test func clipLoudnessTakesThePeakEnvelopeHopsOfEachFrame() throws {
        let clip = Clip(id: "c", mediaRef: "m", mediaType: .audio, startFrame: 30, durationFrames: 3, trimStartFrame: 60, speed: 2)
        #expect(ClipLoudness.sourceRange(of: clip, fps: 30) == 2.0...2.2)
        let envelope = AudioEnvelope(hopSeconds: 1.0 / 30, samples: [1, 5, 2, 0, 7, 3])
        let loudness = try #require(ClipLoudness.frames(of: clip, fps: 30, envelope: envelope))
        #expect(loudness.start == 30 && loudness.frames == [5, 2, 7])
        #expect(ClipLoudness.frames(of: clip, fps: 30, envelope: AudioEnvelope(hopSeconds: 0.01, samples: [])) == nil)
        #expect(ClipLoudness.sourceRange(of: Clip(id: "z", mediaRef: "m", mediaType: .audio, startFrame: 0, durationFrames: 0), fps: 30) == nil)
    }

    @Test func removeSilenceRipplesTheMaskedDeadAirWithAReceipt() throws {
        let state = project([Clip(id: "talk", mediaRef: "m", mediaType: .audio, startFrame: 0, durationFrames: 300)])
        let request = try SilenceTools.removeSilenceRequest(state, ["speechPaddingSeconds": 0], defaults: .default)
        let quiet = [Bool](repeating: false, count: 100) + [Bool](repeating: true, count: 50) + [Bool](repeating: false, count: 163)
        let edit = try SilenceTools.removeSilence(state, request) { _ in
            SilenceRemovalPlanner.removableMask(from: quiet, settings: request.settings)
        }
        #expect(edit.actionName == "Remove Silence (Agent)")
        #expect(edit.extra["sectionsRemoved"] as? Int == 1 && edit.extra["removedFrames"] as? Int == 48)
        #expect(edit.timeline.tracks[0].clips.map(\.durationFrames) == [96, 156])
    }

    @Test func removeSilenceRefusesBadScopesAndReportsMissingDeadAir() throws {
        let state = project([Clip(id: "talk", mediaRef: "m", mediaType: .audio, startFrame: 0, durationFrames: 300)])
        for args: [String: Any] in [["clipIds": []], ["clipIds": [7]], ["clipIds": ["nope"]], ["minimumPauseSeconds": 9], ["persist": true]] {
            #expect(throws: ToolError.self) { try SilenceTools.removeSilenceRequest(state, args, defaults: .default) }
        }
        let request = try SilenceTools.removeSilenceRequest(state, ["clipIds": ["talk", "talk"]], defaults: .default)
        #expect(request.clipIds == ["talk"])
        let error = #expect(throws: ToolError.self) { try SilenceTools.removeSilence(state, request) { _ in nil } }
        #expect(error?.message.hasPrefix("No dead air in the selected clips.") == true)
    }

    @Test func cutCheckMarksUnreadableClipsIncomplete() throws {
        let state = project([
            Clip(id: "a", mediaRef: "m", mediaType: .audio, startFrame: 0, durationFrames: 30, trimEndFrame: 10),
            Clip(id: "b", mediaRef: "m", mediaType: .audio, startFrame: 30, durationFrames: 30),
        ])
        let request = try CutCheckTools.request(state, [:], defaultMinimumPause: 0.5)
        let levels = (0..<30).map { Float($0 % 2 == 0 ? 2 : 0.5) }
        let report = try object(try CutCheckTools.report(request, fps: 30, loudness: ["a": (0, levels)]))
        #expect(report["status"] as? String == "incomplete")
        #expect(report["unmeasuredClipIds"] as? [String] == ["b"])
        #expect(throws: ToolError.self) { try CutCheckTools.report(request, fps: 30, loudness: [:]) }
        #expect(throws: ToolError.self) { try CutCheckTools.request(state, ["trackIndex": 3], defaultMinimumPause: 0.5) }
    }
}
