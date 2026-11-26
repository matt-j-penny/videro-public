import Testing
@testable import Videro

@Suite("Voice markers")
struct VoiceMarkerTests {
    @Test(arguments: [
        ("", "", ""),
        ("  Cut the   pause\nhere ", "", "Cut the pause here"),
        ("Tighten this", "Check audio", "Check audio\nTighten this"),
    ])
    func dictationGoesToCommentAndLeavesName(transcript: String, existing: String, comment: String) {
        var marker = TimelineMarker(name: "Marker 1", startFrame: 12, comment: existing)
        marker.applyVoiceNote(transcript, color: .init(r: 1, g: 0, b: 0))
        #expect(marker.name == "Marker 1")
        #expect(marker.color == .init(r: 1, g: 0, b: 0))
        #expect(marker.comment == comment)
    }

    @Test func dictationIsCutToCommentLimit() {
        var marker = TimelineMarker(name: "Marker 1", startFrame: 0)
        marker.applyVoiceNote(String(repeating: "x", count: TimelineMarker.maximumCommentLength + 10), color: TimelineMarker.defaultColor)
        #expect(marker.comment.count == TimelineMarker.maximumCommentLength)
    }

    @Test func sampleBufferStopsAtLimitAndEmptiesOnTake() {
        let buffer = SampleBuffer()
        buffer.reset(limit: 5)
        [Float](repeating: 1, count: 4).withUnsafeBufferPointer { buffer.append($0) }
        [Float](repeating: 2, count: 4).withUnsafeBufferPointer { buffer.append($0) }
        #expect(buffer.take() == [1, 1, 1, 1, 2])
        #expect(buffer.take().isEmpty)
    }

    @Test(arguments: [(Float(0), Float(0)), (1e-4, 0), (0.0316, 0.4), (1, 1), (4, 1)])
    func levelMapsRMSAcrossSpeechRange(rms: Float, level: Float) {
        #expect(abs(VoiceNoteRecorder.level(rms: rms) - level) < 0.01)
    }
}

@Suite("Voice marker session")
@MainActor
struct VoiceMarkerSessionTests {
    @Test(arguments: [
        VoiceNoteRecorder.Capture(samples: [], sampleRate: 48_000),
        VoiceNoteRecorder.Capture(samples: [0.1], sampleRate: 48_000),
        VoiceNoteRecorder.Capture(samples: [Float](repeating: 0.1, count: 100), sampleRate: 0),
    ])
    func tooShortCaptureTranscribesAsSilenceWithoutReachingTheModel(capture: VoiceNoteRecorder.Capture) async throws {
        #expect(try await ParakeetModelStore.shared.transcribe(capture) == "")
    }

    @Test func cancelEndsActivityWithoutTouchingTheMarker() throws {
        let editor = EditorViewModel()
        let marker = try #require(try editor.changeTimelineMarkers(
            creates: [TimelineMarker(name: "Marker 1", startFrame: 4)], actionName: "Add Marker"
        ).created.first)
        editor.voiceMarkerSession = VoiceMarkerSession(timelineId: editor.activeTimelineId, markerId: marker.id, resumesPlayback: false)
        editor.voiceMarkerActivity.begin(markerId: marker.id)
        editor.cancelVoiceMarker()
        #expect(editor.voiceMarkerSession == nil)
        #expect(editor.voiceMarkerActivity.phase == .idle)
        #expect(editor.timeline.markers == [marker])
    }
}
