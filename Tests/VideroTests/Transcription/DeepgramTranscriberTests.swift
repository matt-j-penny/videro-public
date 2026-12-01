import Foundation
import Testing
@testable import Videro

@Suite("Deepgram transcription")
struct DeepgramTranscriberTests {
    private static let response = Data(#"""
    {"results":{"channels":[{"detected_language":"en","alternatives":[{"transcript":"This this one, uh, workflow.","words":[
      {"word":"this","punctuated_word":"This","start":17.62,"end":17.9},
      {"word":"this","punctuated_word":"this","start":18.5,"end":18.7},
      {"word":"one","start":18.7,"end":18.9},
      {"word":"uh","punctuated_word":"uh,","start":19.3,"end":19.5},
      {"word":"workflow","punctuated_word":"workflow.","start":19.6,"end":20.1}]}]}],
     "utterances":[{"transcript":"This this one, uh, workflow.","start":17.62,"end":20.1}]}}
    """#.utf8)

    @Test func keepsRepeatsFillersAndTheGapsBetweenWords() throws {
        let result = try DeepgramTranscriber.decode(Self.response, requestedLanguage: nil)
        #expect(result.words.map(\.text) == ["This", "this", "one", "uh,", "workflow."])
        #expect(result.words[1].start == 18.5 && result.words[0].end == 17.9)
        #expect(result.segments.count == 1 && result.segments[0].end == 20.1)
        #expect(result.language == "en")
    }

    @Test func rejectsAResponseWithoutAChannel() {
        #expect(throws: DeepgramError.self) {
            try DeepgramTranscriber.decode(Data(#"{"results":{"channels":[]}}"#.utf8), requestedLanguage: nil)
        }
    }

    @Test func requestsVerbatimWordsAndDetectsLanguageUnlessOneIsForced() throws {
        let detected = try #require(URLComponents(url: DeepgramTranscriber.listenURL(preferredLocale: nil, censorProfanity: false), resolvingAgainstBaseURL: false))
        let items = Dictionary(uniqueKeysWithValues: (detected.queryItems ?? []).map { ($0.name, $0.value) })
        #expect(items["filler_words"] == "true" && items["detect_language"] == "true" && items["profanity_filter"] == nil)
        let forced = DeepgramTranscriber.listenURL(preferredLocale: Locale(identifier: "en-GB"), censorProfanity: true).absoluteString
        #expect(forced.contains("language=en-GB") && forced.contains("profanity_filter=true") && !forced.contains("detect_language"))
    }
}
