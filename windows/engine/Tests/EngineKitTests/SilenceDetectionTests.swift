import Foundation
import Testing
@testable import EngineKit
import VideroCore

@Suite("Engine Audio tab silence detection")
struct SilenceDetectionTests {
    private func send(_ fixture: inout AgentToolTests.Fixture, _ command: String, _ fields: [String: Any] = [:]) -> EngineResponse {
        var line = fields
        line["id"] = 3
        line["command"] = command
        line["timelineId"] = fixture.timelineId
        return fixture.engine.handle(line: AgentToolTests.Fixture.line(line))
    }

    private func expected(_ timeline: Timeline, _ settings: SilenceRemovalSettings) throws -> DeadAirRemoval.Result {
        let analysis = SpeechActivity.Analysis(chunkCount: 313, segments: [.init(start: 0, end: 3), .init(start: 5, end: 10)])
        let waveform = (0..<2000).map { (600..<1000).contains($0) ? Float(1) : 0.1 }
        let quiet = try #require(SpeechActivity.quietNonSpeechMask(speech: analysis.mask, waveform: waveform))
        return try #require(DeadAirRemoval.removeAll(from: timeline, settings: settings, ripplingMarkers: true, multicamGroups: []) { _ in
            SilenceRemovalPlanner.removableMask(from: quiet, settings: settings)
        })
    }

    @Test func listsFilesToAnalyzeThenMarksTheirDeadAirWithoutAnalyzingAgain() throws {
        let host = FakeAudioHost()
        var fixture = try AgentToolTests.Fixture(host: host.link)
        defer { fixture.remove() }

        let waiting = try #require(send(&fixture, "silenceDetection").silence)
        #expect(waiting.sectionCount == 0 && waiting.clips.isEmpty)
        #expect(waiting.pendingPaths.count == 1 && waiting.pendingPaths[0].hasSuffix("media/talk.m4a"))
        #expect(host.callbacks.first?["cachedOnly"] as? Bool == true)

        host.analyzed = true
        let found = try #require(send(&fixture, "silenceDetection").silence)
        let clip = try #require(found.clips.first)
        #expect(found.sectionCount == 1 && found.pendingPaths.isEmpty)
        #expect(clip.clipId == "talk" && clip.startFrame == 0 && clip.durationFrames == 300 && clip.ranges.count == 1)
        #expect((90..<150).contains(clip.ranges[0][0]) && (90..<150).contains(clip.ranges[0][1]))

        let asked = host.callbacks.count
        _ = send(&fixture, "silenceDetection")
        #expect(host.callbacks.count == asked)
    }

    @Test func removeRipplesTheMarkedDeadAirWithTheTabsSettingsAsOneUndoStep() throws {
        let host = FakeAudioHost()
        host.analyzed = true
        var fixture = try AgentToolTests.Fixture(host: host.link)
        defer { fixture.remove() }
        let before = try #require(fixture.engine.file?.timelines[0])
        let settings = try #require(SilenceRemovalSettings(minimumPauseSeconds: 0.4, speechPaddingSeconds: 0.1))

        let shown = try #require(send(&fixture, "silenceDetection", ["minimumPauseSeconds": 0.4, "speechPaddingSeconds": 0.1]).silence)
        #expect(shown.minimumPauseSeconds == 0.4 && shown.speechPaddingSeconds == 0.1)
        let removed = send(&fixture, "removeDeadAir")
        #expect(removed.ok && removed.changed == true && removed.message == nil)
        #expect(removed.editState?.undoActionName == "Remove Dead Air" && fixture.engine.history.undoStack.count == 1)
        let layout = { (timeline: Timeline?) in timeline?.tracks.map { $0.clips.map { [$0.startFrame, $0.durationFrames, $0.trimStartFrame] } } }
        #expect(layout(fixture.engine.file?.timelines[0]) == layout(try expected(before, settings).timeline))

        _ = fixture.call("undo")
        #expect(fixture.engine.file?.timelines[0] == before)
        let text = try #require(fixture.call("remove_silence").toolResult?.text)
        let receipt = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        #expect(receipt["minimumPauseSeconds"] as? Double == 0.4 && receipt["speechPaddingSeconds"] as? Double == 0.1)
    }

    @Test func removeBeforeAnalysisRefusesWithoutAnUndoStep() throws {
        let host = FakeAudioHost()
        var fixture = try AgentToolTests.Fixture(host: host.link)
        defer { fixture.remove() }
        let response = send(&fixture, "removeDeadAir")
        #expect(!response.ok && response.error == "refused")
        #expect(fixture.engine.history.undoStack.isEmpty && fixture.engine.file?.timelines[0].tracks[0].clips.count == 1)
    }

    @Test func refusesSettingsOutsideTheMacsRangesAndKeepsTheOldOnes() throws {
        var fixture = try AgentToolTests.Fixture(host: FakeAudioHost().link)
        defer { fixture.remove() }
        let refused = send(&fixture, "silenceDetection", ["minimumPauseSeconds": 0.1])
        #expect(!refused.ok && refused.error == "invalid_value")
        #expect(fixture.engine.silenceRemovalSettings == .default)
    }
}
