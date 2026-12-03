import Foundation
import VideroCore

/// Arguments of the Index tab's transcript command.
struct TranscriptIndexRequest: Decodable {
    var timelineId: String?
    var transcriptDirectory: String?
    /// The playhead, for each document's current row.
    var frame: Int?
}

/// A timeline's transcripts as the Index tab browses them: its dialogue and its caption groups.
public struct TranscriptIndexReply: Encodable, Sendable {
    public struct Row: Encodable, Sendable {
        public var id: String
        public var clipId: String
        public var text: String
        public var startFrame: Int
        public var endFrame: Int
        public var timecode: String
        public var durationLabel: String?
    }

    public struct Document: Encodable, Sendable {
        /// Caption groups: the group and the designation of the track holding it, such as V2.
        public var captionGroupId: String?
        public var trackDesignation: String?
        public var rows: [Row]
        /// The row playing at the request's frame.
        public var currentRowId: String?
    }

    /// The dominant speech track's phrases; nil while files need transcribing or when nothing is spoken.
    public var transcript: Document?
    public var captions: [Document]
    /// Whether any clip has audio to transcribe.
    public var hasSpeechSource: Bool
}

extension Engine {
    static let transcriptIndexCommands: Set<String> = ["timelineTranscript"]

    /// Reads cached transcripts only; files still to transcribe come back in `transcriptsNeeded` for the app to transcribe.
    func transcriptIndexCommand(line: String, requestId: Int) throws -> EngineResponse {
        let r = try JSONDecoder().decode(TranscriptIndexRequest.self, from: Data(line.utf8))
        guard let timelineId = r.timelineId, let directory = r.transcriptDirectory else {
            throw EngineError(code: "invalid_request", message: "timelineTranscript requires timelineId and transcriptDirectory")
        }
        let timeline = try self.timeline(timelineId)
        let project = projectState(timeline, frame: r.frame ?? 0)
        let targets = project.captionTargets(ids: [])
        var response = EngineResponse(id: requestId, ok: true)
        var transcript: TimelineTranscriptDocument?
        if !targets.isEmpty {
            let session = TranscriptSession(language: nil, scope: .automatic, project: project)
            do {
                switch try cachedTranscripts(for: session, project: project, directory: URL(fileURLWithPath: directory, isDirectory: true)) {
                case .found(let set):
                    transcript = TimelineTranscriptDocument.dominantSpeech(in: timeline, targets: targets, results: set.results)
                case .missing(let jobs):
                    response.transcriptsNeeded = jobs
                }
            } catch let error as ToolError {
                throw EngineError(code: "unreadable", message: error.message)
            }
        }
        let designations = Dictionary(timeline.tracks.indices.map { (timeline.tracks[$0].id, timeline.trackDesignation(at: $0)) },
                                      uniquingKeysWith: { first, _ in first })
        response.transcriptIndex = TranscriptIndexReply(
            transcript: transcript.map { Self.indexDocument($0, frame: r.frame) },
            captions: TimelineTranscriptDocument.captionGroups(in: timeline).map {
                var document = Self.indexDocument($0, frame: r.frame)
                document.trackDesignation = $0.sourceTrackId.flatMap { designations[$0] }
                return document
            },
            hasSpeechSource: !targets.isEmpty
        )
        return response
    }

    private static func indexDocument(_ document: TimelineTranscriptDocument, frame: Int?) -> TranscriptIndexReply.Document {
        let rows = document.rows.map {
            TranscriptIndexReply.Row(id: $0.id, clipId: $0.clipId, text: $0.text, startFrame: $0.startFrame, endFrame: $0.endFrame,
                                     timecode: formatTimecode(frame: $0.startFrame, fps: document.fps),
                                     durationLabel: $0.durationLabel(fps: document.fps))
        }
        return TranscriptIndexReply.Document(
            captionGroupId: document.sourceCaptionGroupId, rows: rows,
            currentRowId: frame.flatMap { TimelineTranscriptPlayheadIndex(sortedRows: document.rows).currentRow(at: $0)?.id }
        )
    }
}
