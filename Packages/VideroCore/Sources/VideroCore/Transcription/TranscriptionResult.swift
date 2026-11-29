import Foundation

public struct TranscriptionWord: Sendable, Codable {
    public let text: String
    public let start: Double?
    public let end: Double?
    public let speaker: String?

    public init(text: String, start: Double?, end: Double?, speaker: String? = nil) {
        self.text = text
        self.start = start
        self.end = end
        self.speaker = speaker
    }
}

public struct TranscriptionSegment: Sendable, Codable {
    public let text: String
    public let start: Double
    public let end: Double
    public let speaker: String?

    public init(text: String, start: Double, end: Double, speaker: String? = nil) {
        self.text = text
        self.start = start
        self.end = end
        self.speaker = speaker
    }
}

public struct TranscriptionResult: Sendable, Codable {
    public let text: String
    public let language: String?
    public let words: [TranscriptionWord]
    public let segments: [TranscriptionSegment]

    public init(text: String, language: String?, words: [TranscriptionWord], segments: [TranscriptionSegment]) {
        self.text = text
        self.language = language
        self.words = words
        self.segments = segments
    }

    /// Shifts all timestamps back into source time after transcribing an extracted range
    public func offsetting(by offset: Double) -> TranscriptionResult {
        guard offset != 0 else { return self }
        return TranscriptionResult(
            text: text,
            language: language,
            words: words.map {
                TranscriptionWord(
                    text: $0.text,
                    start: $0.start.map { $0 + offset },
                    end: $0.end.map { $0 + offset },
                    speaker: $0.speaker
                )
            },
            segments: segments.map {
                TranscriptionSegment(text: $0.text, start: $0.start + offset, end: $0.end + offset, speaker: $0.speaker)
            }
        )
    }
}
