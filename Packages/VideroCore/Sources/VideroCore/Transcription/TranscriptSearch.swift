import Foundation

/// Exact keyword search over cached transcripts
public enum TranscriptSearch {
    public struct Hit: Equatable, Sendable {
        public let assetID: String
        public let start: Double
        public let end: Double
        public let text: String

        public init(assetID: String, start: Double, end: Double, text: String) {
            self.assetID = assetID
            self.start = start
            self.end = end
            self.text = text
        }
    }

    /// Segments matching every query term, in asset order; `transcript` returns an asset's cached transcript, if any.
    public static func search(
        query: String, assetIds: [String], limit: Int = 20, transcript: (String) -> TranscriptionResult?
    ) -> [Hit] {
        let terms = terms(in: query)
        guard !terms.isEmpty, limit > 0 else { return [] }

        var hits: [Hit] = []
        for id in assetIds {
            guard let result = transcript(id) else { continue }
            for segment in result.segments where matches(segment.text, terms: terms) {
                hits.append(Hit(assetID: id, start: segment.start, end: segment.end, text: segment.text))
                if hits.count >= limit { return hits }
            }
        }
        return hits
    }

    /// Query split into words, edge punctuation stripped (so "budget," → "budget").
    public static func terms(in query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }
            .filter { !$0.isEmpty }
    }

    public static func matches(_ text: String, terms: [String]) -> Bool {
        terms.allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }
}
