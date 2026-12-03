import Foundation
import Testing
@testable import EngineKit
import VideroCore

@Suite("Engine transcript index")
struct TranscriptIndexTests {
    @Test func listsFilesToTranscribeThenShowsTheCachedDialogue() throws {
        var f = try MediaLibraryTests.Fixture()
        defer { f.remove() }
        let transcripts = f.dir.appendingPathComponent("Transcripts", isDirectory: true)
        try FileManager.default.createDirectory(at: transcripts, withIntermediateDirectories: true)
        let mediaId = try #require(f.send("importMedia", ["paths": [try f.video("a.mov")]]).library?.mediaIds?.first)
        f.send("addToTimeline", ["timelineId": f.timelineId, "mediaIds": [mediaId], "frame": 0])
        let request: [String: Any] = ["timelineId": f.timelineId, "transcriptDirectory": transcripts.path, "frame": 3]

        let missing = f.send("timelineTranscript", request)
        let job = try #require(missing.transcriptsNeeded?.first)
        #expect(missing.ok && missing.transcriptIndex?.transcript == nil && missing.transcriptIndex?.hasSpeechSource == true)
        #expect(job.mediaRef == mediaId)

        let words = [TranscriptionWord(text: "Hello", start: 0, end: 0.4), TranscriptionWord(text: "there.", start: 0.5, end: 0.9)]
        let result = TranscriptionResult(text: "Hello there.", language: nil, words: words,
                                         segments: [TranscriptionSegment(text: "Hello there.", start: 0, end: 0.9, speaker: nil)])
        try JSONEncoder().encode(result).write(to: URL(fileURLWithPath: job.outPath))

        let found = f.send("timelineTranscript", request)
        let transcript = try #require(found.transcriptIndex?.transcript)
        let row = try #require(transcript.rows.first)
        #expect(found.transcriptsNeeded == nil && transcript.rows.map(\.text) == ["Hello there."])
        #expect(row.timecode == "00:00:00:00" && row.startFrame == 0 && row.durationLabel != nil)
        #expect(transcript.currentRowId == row.id && f.engine.history.undoStack.count == 2)
    }

    @Test func captionGroupsCarryTheirTrackDesignation() throws {
        var f = try MediaLibraryTests.Fixture()
        defer { f.remove() }
        var cue = Clip(id: "cue", mediaRef: "text", mediaType: .text, startFrame: 10, durationFrames: 20)
        cue.textContent = "Welcome back"
        cue.captionGroupId = "group"
        f.engine.file!.timelines[0].tracks.insert(Track(type: .video, clips: [cue]), at: 0)

        let reply = try #require(f.send("timelineTranscript", ["timelineId": f.timelineId, "transcriptDirectory": f.dir.path, "frame": 0]).transcriptIndex)
        let captions = try #require(reply.captions.first)
        #expect(reply.transcript == nil && !reply.hasSpeechSource)
        #expect(captions.captionGroupId == "group" && captions.trackDesignation == f.engine.file!.timelines[0].trackDesignation(at: 0))
        #expect(captions.rows.map(\.text) == ["Welcome back"] && captions.currentRowId == nil)
    }

    @Test func aMarkerChangeNamesItsUndoStep() throws {
        var f = try MediaLibraryTests.Fixture()
        defer { f.remove() }
        let id = try #require(f.send("addMarker", ["timelineId": f.timelineId, "frame": 5]).markerId)
        var marker = try #require(f.engine.file?.timelines[0].markers.first { $0.id == id })
        marker.status = .review
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(marker))

        let changed = f.send("updateMarker", ["timelineId": f.timelineId, "marker": encoded, "markerChange": "status"])
        let refused = f.send("updateMarker", ["timelineId": f.timelineId, "marker": encoded, "markerChange": "everything"])
        #expect(changed.editState?.undoActionName == "Change Marker Status")
        #expect(refused.error == "invalid_request" && f.engine.history.undoStack.count == 2)
    }
}
