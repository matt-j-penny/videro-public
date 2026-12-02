import Foundation

extension ToolExecutor {
    private static let inspectMaxSegments = 400

    static func parseLocale(_ args: [String: Any], path: String) async throws -> Locale? {
        guard let lang = args.string("language") else { return nil }
        let candidate = Locale(identifier: lang)
        guard let match = Transcription.matchLocale(candidates: [candidate], supported: await Transcription.supportedLocales()) else {
            throw ToolError("\(path): on-device transcription does not support language '\(lang)'.")
        }
        return match
    }

    func getTranscript(_ editor: EditorViewModel, _ args: [String: Any]) async throws -> ToolResult {
        let project = editor.agentProjectState
        let scope = try TranscriptTools.getTranscriptSession(project, args, language: nil).scope
        let locale = try await Self.parseLocale(args, path: "get_transcript")
        let session = TranscriptSession(language: locale?.identifier, scope: scope, project: project)
        let transcripts = try await editor.transcriptSet(for: session)
        let json = try TranscriptTools.getTranscript(editor.agentProjectState, args, session: session, transcripts: transcripts)
        lastTranscriptSession = session
        return .ok(json)
    }

    func timelineTranscript(
        _ editor: EditorViewModel,
        session: TranscriptSession
    ) async throws -> TimelineTranscript {
        let transcripts = try await editor.transcriptSet(for: session)
        return TranscriptTools.timelineTranscript(editor.agentProjectState, session: session, transcripts: transcripts)
    }

    static func timelineMappingMeta(clip: Clip, fps: Int) -> [String: Any] {
        [
            "clipId": clip.id,
            "clipStartFrame": clip.startFrame,
            "clipEndFrame": clip.endFrame,
            "fps": fps,
            "note": "transcription segments/words are project frames for this clip; out-of-range entries are dropped.",
        ]
    }

    static func transcriptionMeta(
        from transcript: TranscriptionResult,
        mapping: (clip: Clip, fps: Int)? = nil,
        includeWords: Bool = false
    ) -> [String: Any] {
        var out: [String: Any] = [
            "timing": mapping == nil ? "sourceSeconds" : "projectFrames",
        ]
        if let lang = transcript.language { out["language"] = lang }

        let rows: [(row: [Any], sourceEnd: Double)]
        if let mapping {
            rows = transcript.segments.compactMap { s in
                guard let f = TranscriptTools.spanFrames(start: s.start, end: s.end, clip: mapping.clip, fps: mapping.fps) else { return nil }
                return ([s.text, f.start, f.end], s.end)
            }
        } else {
            rows = transcript.segments.map { ([$0.text, round2OrNull($0.start), round2OrNull($0.end)], $0.end) }
        }
        out["segments"] = rows.prefix(inspectMaxSegments).map(\.row)
        if rows.count > inspectMaxSegments, let lastEnd = rows.prefix(inspectMaxSegments).last?.sourceEnd {
            out["totalSegments"] = rows.count
            out["nextStartSeconds"] = round2OrNull(lastEnd)
            out["segmentsNote"] = "First \(inspectMaxSegments) of \(rows.count) segments. Continue with startSeconds = nextStartSeconds."
        }

        if includeWords {
            let words: [[Any]]
            if let mapping {
                words = wordFrames(transcript, clip: mapping.clip, fps: mapping.fps).map { [$0.text, $0.start, $0.end] }
            } else {
                words = transcript.words.map { [$0.text, round2OrNull($0.start), round2OrNull($0.end)] }
            }
            out["words"] = Array(words.prefix(TranscriptTools.transcriptWordLimit))
            if words.count > TranscriptTools.transcriptWordLimit {
                out["totalWords"] = words.count
                out["wordsNote"] = "First \(TranscriptTools.transcriptWordLimit) of \(words.count) words. Narrow with startSeconds/endSeconds."
            }
        }
        return out
    }

    private static func wordFrames(_ transcript: TranscriptionResult, clip: Clip, fps: Int) -> [(text: String, start: Int, end: Int)] {
        transcript.words.compactMap { word in
            guard let start = word.start, let end = word.end,
                  let frames = TranscriptTools.spanFrames(start: start, end: end, clip: clip, fps: fps) else { return nil }
            return (word.text, frames.start, frames.end)
        }
    }

    private static func round2OrNull(_ x: Double?) -> Any {
        guard let x, x.isFinite else { return NSNull() }
        return NSDecimalNumber(string: String(format: "%.2f", x))
    }
}
