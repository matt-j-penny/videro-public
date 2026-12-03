import Foundation
import Testing
@testable import VideroCore

@Suite("TranscriptSearch")
struct TranscriptSearchTests {
    @Test func parsesTermsStrippingEdgePunctuation() {
        #expect(TranscriptSearch.terms(in: "  budget, meeting!  ") == ["budget", "meeting"])
        #expect(TranscriptSearch.terms(in: "don't stop") == ["don't", "stop"])
        #expect(TranscriptSearch.terms(in: "...") == [])
        #expect(TranscriptSearch.terms(in: "") == [])
    }

    @Test func matchesAllTermsAnyOrder() {
        let text = "We reviewed the Q3 budget at the morning meeting."
        #expect(TranscriptSearch.matches(text, terms: ["budget", "meeting"]))
        #expect(TranscriptSearch.matches(text, terms: ["meeting", "budget"]))
        #expect(!TranscriptSearch.matches(text, terms: ["budget", "harbor"]))
    }

    @Test func caseAndDiacriticInsensitiveAndPartialWord() {
        #expect(TranscriptSearch.matches("Visit the CAFÉ downtown", terms: ["cafe"]))
        #expect(TranscriptSearch.matches("she was running fast", terms: ["run"]))
    }

    @Test func searchReturnsMatchingSegmentsInAssetOrderUpToTheLimit() {
        func transcript(_ lines: [String]) -> TranscriptionResult {
            TranscriptionResult(text: "", language: nil, words: [], segments: lines.enumerated().map {
                TranscriptionSegment(text: $0.element, start: Double($0.offset), end: Double($0.offset) + 1, speaker: nil)
            })
        }
        let cached = ["a": transcript(["the budget", "lunch"]), "b": transcript(["budget again", "budget once more"])]
        let hits = TranscriptSearch.search(query: "budget", assetIds: ["a", "missing", "b"], limit: 2) { cached[$0] }
        #expect(hits == [
            TranscriptSearch.Hit(assetID: "a", start: 0, end: 1, text: "the budget"),
            TranscriptSearch.Hit(assetID: "b", start: 0, end: 1, text: "budget again"),
        ])
    }
}
