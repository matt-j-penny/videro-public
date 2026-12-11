import Foundation
import Testing
@testable import EngineKit
import VideroCore

/// A host that answers speechActivity and loudness callbacks for the fixture's 10-second talk and records what it was asked.
final class FakeAudioHost {
    var callbacks: [[String: Any]] = []
    var pending: [String] = []
    /// Speech from 0–3 s and 5–10 s; quiet waveform and loudness between.
    var speechReply = #"{"chunkCount":313,"segments":[{"start":0,"end":3},{"start":5,"end":10}],"waveform":"# + FakeAudioHost.waveform + "}"
    var loudnessHop = 0.0025
    var loudnessError: String?
    /// Whether the app's background analysis has finished, which cachedOnly callbacks wait for.
    var analyzed = false

    static let waveform: String = {
        let values = (0..<2000).map { i in (600..<1000).contains(i) ? "1" : "0.1" }
        return "[" + values.joined(separator: ",") + "]"
    }()

    var link: HostLink {
        HostLink(
            send: { [self] data in
                let callback = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
                callbacks.append(callback)
                switch callback["callback"] as? String {
                case "speechActivity" where callback["cachedOnly"] as? Bool == true && !analyzed:
                    pending.append(#"{"error":"pending"}"#)
                case "speechActivity":
                    pending.append(speechReply)
                case "loudness":
                    if let loudnessError {
                        pending.append(#"{"error":"\#(loudnessError)"}"#)
                        return
                    }
                    let start = callback["startSeconds"] as? Double ?? 0, end = callback["endSeconds"] as? Double ?? 0
                    let count = Int(((end - start) / loudnessHop).rounded(.up))
                    let samples = (0..<count).map { i -> String in
                        let t = start + Double(i) * loudnessHop
                        return (3..<5).contains(t) ? "0.01" : "2"
                    }
                    pending.append(#"{"hopSeconds":\#(loudnessHop),"samples":[\#(samples.joined(separator: ","))]}"#)
                default:
                    pending.append(#"{"error":"unexpected"}"#)
                }
            },
            receive: { [self] in pending.isEmpty ? nil : pending.removeFirst() }
        )
    }
}

@Suite("Engine silence and cut check tools")
struct AudioToolTests {
    private func json(_ response: EngineResponse) throws -> [String: Any] {
        let text = try #require(response.toolResult?.text)
        return try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    @Test func removeSilenceCutsTheHostsDeadAirAsTheMacPlansItInOneUndoStep() throws {
        let host = FakeAudioHost()
        var fixture = try AgentToolTests.Fixture(host: host.link)
        defer { fixture.remove() }
        let before = try #require(fixture.engine.file?.timelines[0])

        let response = fixture.call("remove_silence", ["minimumPauseSeconds": 0.4, "speechPaddingSeconds": 0.1])
        #expect(response.toolResult?.isError == false, "\(response.toolResult?.text ?? "")")
        #expect(response.editState?.undoActionName == "Remove Silence (Agent)")
        let callback = try #require(host.callbacks.first)
        #expect(callback["callback"] as? String == "speechActivity" && callback["id"] as? Int == 2)
        #expect((callback["path"] as? String)?.hasSuffix("media/talk.m4a") == true)

        let settings = try #require(SilenceRemovalSettings(minimumPauseSeconds: 0.4, speechPaddingSeconds: 0.1))
        let analysis = SpeechActivity.Analysis(chunkCount: 313, segments: [.init(start: 0, end: 3), .init(start: 5, end: 10)])
        let waveform = (0..<2000).map { (600..<1000).contains($0) ? Float(1) : 0.1 }
        let quiet = try #require(SpeechActivity.quietNonSpeechMask(speech: analysis.mask, waveform: waveform))
        let expected = try #require(DeadAirRemoval.removeAll(from: before, settings: settings, ripplingMarkers: true, multicamGroups: []) { _ in
            SilenceRemovalPlanner.removableMask(from: quiet, settings: settings)
        })
        let receipt = try json(response)
        #expect(receipt["sectionsRemoved"] as? Int == 1)
        #expect(receipt["removedFrames"] as? Int == expected.removedFrames)
        #expect((50...54).contains(expected.removedFrames))
        let layout = { (timeline: Timeline?) in timeline?.tracks.map { $0.clips.map { [$0.startFrame, $0.durationFrames, $0.trimStartFrame] } } }
        #expect(layout(fixture.engine.file?.timelines[0]) == layout(expected.timeline))
        #expect(layout(expected.timeline)?.first?.count == 2)

        _ = fixture.call("undo")
        #expect(fixture.engine.file?.timelines[0] == before)
    }

    @Test func removeSilenceWithoutTheSpeechModelAsksForItAndChangesNothing() throws {
        let host = FakeAudioHost()
        host.speechReply = #"{"error":"model_not_installed"}"#
        var fixture = try AgentToolTests.Fixture(host: host.link)
        defer { fixture.remove() }
        let response = fixture.call("remove_silence")
        #expect(response.toolResult?.isError == true)
        #expect(response.toolResult?.text == HostLink.speechModelMissingMessage)
        #expect(response.editState?.undoActionName == nil)
    }

    @Test func removeSilenceNamesFilesTheHostCouldNotRead() throws {
        let host = FakeAudioHost()
        host.speechReply = #"{"error":"unreadable_media: talk.m4a: Invalid data"}"#
        var fixture = try AgentToolTests.Fixture(host: host.link)
        defer { fixture.remove() }
        let text = try #require(fixture.call("remove_silence").toolResult?.text)
        #expect(text.hasPrefix("No dead air on the timeline."))
        #expect(text.contains("Couldn't analyze speech in talk.m4a (unreadable_media"))
    }

    @Test func checkCutsMeasuresEachClipThroughTheHostAndReportsThePause() throws {
        let host = FakeAudioHost()
        var fixture = try AgentToolTests.Fixture(host: host.link)
        defer { fixture.remove() }
        let report = try json(fixture.call("check_cuts", ["minimumPauseSeconds": 1]))
        let callback = try #require(host.callbacks.first)
        #expect(callback["callback"] as? String == "loudness")
        #expect(callback["startSeconds"] as? Double == 0 && callback["endSeconds"] as? Double == 10)
        #expect(report["status"] as? String == "issues")
        let pauses = try #require(report["longPauses"] as? [[String: Any]])
        #expect(pauses.count == 1)
        #expect(pauses.first?["startFrame"] as? Int == 90 && pauses.first?["endFrame"] as? Int == 150)
        #expect(fixture.engine.file?.timelines[0].tracks[0].clips.count == 1)
    }

    @Test func checkCutsReportsUnreadableAudio() throws {
        let host = FakeAudioHost()
        host.loudnessError = "no_audio"
        var fixture = try AgentToolTests.Fixture(host: host.link)
        defer { fixture.remove() }
        let response = fixture.call("check_cuts")
        #expect(response.toolResult?.isError == true)
        #expect(response.toolResult?.text == "check_cuts: cannot check track 0 because its audio could not be read.")
    }

    @Test(arguments: [(1.0, 1), (3.0, 0)])
    func tightenCutsMeasuresThroughTheHostAndHonorsTheMinimumPause(minimumPause: Double, pausesRemoved: Int) throws {
        let host = FakeAudioHost()
        var fixture = try AgentToolTests.Fixture(host: host.link)
        defer { fixture.remove() }
        let response = fixture.call("tighten_cuts", ["handleFrames": 2, "minimumPauseSeconds": minimumPause])
        let receipt = try json(response)
        #expect(host.callbacks.first?["callback"] as? String == "loudness")
        #expect(response.changed == (pausesRemoved > 0))
        #expect(receipt["pausesRemoved"] as? Int == pausesRemoved && receipt["edgesTrimmed"] as? Int == 0)
        #expect(fixture.engine.file?.timelines[0].tracks[0].clips.count == 1 + pausesRemoved)
    }
}

