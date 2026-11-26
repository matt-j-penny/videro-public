import Foundation

/// One hold of the voice marker key: the marker being dictated into plus the microphone capture.
@MainActor
final class VoiceMarkerSession {
    let timelineId: String
    let markerId: String
    let resumesPlayback: Bool
    let recorder = VoiceNoteRecorder()
    var start: Task<Void, Error>?
    var isFinishing = false

    init(timelineId: String, markerId: String, resumesPlayback: Bool) {
        self.timelineId = timelineId
        self.markerId = markerId
        self.resumesPlayback = resumesPlayback
    }
}

/// Narrow observable state for the marker editor; mic level updates must not invalidate the editor.
@MainActor
@Observable
final class VoiceMarkerActivity {
    enum Phase: Equatable {
        case idle
        case recording
        case transcribing
    }

    struct Completion: Equatable {
        let id = UUID()
        let markerId: String
        let text: String
    }

    private(set) var markerId: String?
    private(set) var phase: Phase = .idle
    var level: Float = 0
    /// Delivered to the open marker editor, which adds it to its draft and stays open.
    var completion: Completion?

    func begin(markerId: String) {
        self.markerId = markerId
        phase = .recording
        level = 0
    }

    func beginTranscribing() {
        phase = .transcribing
        level = 0
    }

    func end() {
        markerId = nil
        phase = .idle
        level = 0
    }
}

extension TimelineMarker {
    /// Marks the marker as dictated and adds the text to the comment, after any existing comment.
    mutating func applyVoiceNote(_ transcript: String, color: TextStyle.RGBA) {
        self.color = color
        let text = transcript.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !text.isEmpty else { return }
        let combined = comment.isEmpty ? text : comment + "\n" + text
        comment = String(combined.prefix(Self.maximumCommentLength))
    }
}

extension EditorViewModel {
    var isVoiceMarkerActive: Bool { voiceMarkerSession != nil }

    func beginVoiceMarker(markerId: String) {
        guard voiceMarkerSession == nil, timelineMarker(id: markerId) != nil else { return }
        let models = ParakeetModelStore.shared
        guard models.state == .installed || models.state == .unknown else {
            refuseWithToast(L10n.string("Download a transcription model in Settings to add voice markers."))
            return
        }
        let session = VoiceMarkerSession(
            timelineId: activeTimelineId,
            markerId: markerId,
            resumesPlayback: isPlaying && VoiceMarkerSettings.resumesPlayback
        )
        pause()
        voiceMarkerSession = session
        let activity = voiceMarkerActivity
        activity.begin(markerId: markerId)
        models.prepare()
        let recorder = session.recorder
        let deviceID = VoiceMarkerSettings.microphoneID
        session.start = Task {
            try await recorder.start(deviceID: deviceID) { level in
                Task { @MainActor in
                    guard activity.phase == .recording, activity.markerId == markerId else { return }
                    activity.level = level
                }
            }
        }
    }

    func finishVoiceMarker() {
        guard let session = voiceMarkerSession, !session.isFinishing else { return }
        session.isFinishing = true
        voiceMarkerActivity.beginTranscribing()
        Task {
            let outcome: Result<String, Error>
            do {
                try await session.start?.value
                let capture = await session.recorder.stop()
                outcome = .success(try await ParakeetModelStore.shared.transcribe(capture))
            } catch {
                _ = await session.recorder.stop()
                outcome = .failure(error)
            }
            guard voiceMarkerSession === session else { return }
            voiceMarkerSession = nil
            voiceMarkerActivity.end()
            deliverVoiceNote(outcome, markerId: session.markerId)
            if session.resumesPlayback { play() }
        }
    }

    func cancelVoiceMarker() {
        guard let session = voiceMarkerSession else { return }
        voiceMarkerSession = nil
        voiceMarkerActivity.end()
        session.start?.cancel()
        Task { _ = await session.recorder.stop() }
    }

    /// The open editor owns the draft, so it receives the text; otherwise the marker is edited directly.
    private func deliverVoiceNote(_ outcome: Result<String, Error>, markerId: String) {
        var text = ""
        switch outcome {
        case .success(let transcript):
            text = transcript
            if text.isEmpty { refuseWithToast(L10n.string("No speech detected.")) }
        case .failure(let error):
            Log.transcription.error("voice marker transcription failed: \(Log.detail(error))")
            let reason = switch error {
            case VoiceNoteRecorder.RecorderError.microphoneDenied:
                L10n.string("Allow microphone access in System Settings to dictate markers.")
            case ParakeetModelStore.ModelError.notInstalled, ParakeetModelStore.ModelError.unavailable:
                L10n.string("Download a transcription model in Settings to add voice markers.")
            default:
                L10n.string("Couldn't transcribe the voice note.")
            }
            refuseWithToast(reason)
        }
        if presentedTimelineMarkerEditorId == markerId {
            voiceMarkerActivity.completion = .init(markerId: markerId, text: text)
            return
        }
        guard var marker = timelineMarker(id: markerId) else { return }
        marker.applyVoiceNote(text, color: VoiceMarkerSettings.color)
        do {
            _ = try changeTimelineMarkers(updates: [marker], actionName: "Edit Marker")
        } catch {
            refuseWithToast(L10n.string("Couldn't add the voice note to the marker."))
        }
    }
}
