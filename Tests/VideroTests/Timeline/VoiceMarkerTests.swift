import Testing
@testable import Videro

@Suite("Voice markers")
struct VoiceMarkerTests {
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
