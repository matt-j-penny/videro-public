import Foundation
import Testing
@testable import Videro

@Suite("Deepgram transcription requests")
struct DeepgramTranscriberTests {
    @Test func requestsVerbatimWordsAndDetectsLanguageUnlessOneIsForced() throws {
        let detected = try #require(URLComponents(url: DeepgramTranscriber.listenURL(preferredLocale: nil, censorProfanity: false), resolvingAgainstBaseURL: false))
        let items = Dictionary(uniqueKeysWithValues: (detected.queryItems ?? []).map { ($0.name, $0.value) })
        #expect(items["filler_words"] == "true" && items["detect_language"] == "true" && items["profanity_filter"] == nil)
        let forced = DeepgramTranscriber.listenURL(preferredLocale: Locale(identifier: "en-GB"), censorProfanity: true).absoluteString
        #expect(forced.contains("language=en-GB") && forced.contains("profanity_filter=true") && !forced.contains("detect_language"))
    }
}
