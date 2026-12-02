import Foundation

public enum DeepgramError: LocalizedError, Equatable {
    case rejectedKey
    case requestFailed(status: Int, message: String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .rejectedKey: "Deepgram rejected the API key."
        case .requestFailed(let status, let message): "Deepgram returned HTTP \(status): \(message)"
        case .invalidResponse: "Deepgram returned an unreadable response."
        }
    }
}

/// Deepgram's pre-recorded API as Videro uses it: verbatim words (fillers and repeats kept) with timing.
public enum Deepgram {
    public static let baseURL = URL(string: "https://api.deepgram.com/v1")!
    /// Authorizes a key without transcribing anything.
    public static let verifyURL = baseURL.appendingPathComponent("projects")
    public static let audioContentType = "audio/wav"
    public static let requestTimeoutSeconds: Double = 900

    public static func authorization(apiKey: String) -> String { "Token \(apiKey)" }

    /// `language` is a BCP 47 tag; nil asks Deepgram to detect it.
    public static func listenURL(language: String?, censorProfanity: Bool) -> URL {
        var items = [
            URLQueryItem(name: "model", value: "nova-2"),
            URLQueryItem(name: "smart_format", value: "true"),
            URLQueryItem(name: "punctuate", value: "true"),
            URLQueryItem(name: "paragraphs", value: "true"),
            URLQueryItem(name: "utterances", value: "true"),
            URLQueryItem(name: "filler_words", value: "true"),
        ]
        if let language {
            items.append(URLQueryItem(name: "language", value: language))
        } else {
            items.append(URLQueryItem(name: "detect_language", value: "true"))
        }
        if censorProfanity { items.append(URLQueryItem(name: "profanity_filter", value: "true")) }
        var components = URLComponents(url: baseURL.appendingPathComponent("listen"), resolvingAgainstBaseURL: false)!
        components.queryItems = items
        return components.url!
    }

    /// Nil for a success status; otherwise the error the response body explains.
    public static func error(status: Int, body: Data, statusText: String) -> DeepgramError? {
        switch status {
        case 200..<300: return nil
        case 401, 403: return .rejectedKey
        default:
            let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
            return .requestFailed(status: status, message: (object?["err_msg"] as? String) ?? statusText)
        }
    }

    public static func decode(_ data: Data, requestedLanguage: String?) throws -> TranscriptionResult {
        guard let response = try? JSONDecoder().decode(Response.self, from: data),
              let channel = response.results.channels.first,
              let alternative = channel.alternatives.first else { throw DeepgramError.invalidResponse }
        let words = alternative.words.map {
            TranscriptionWord(text: $0.punctuatedWord ?? $0.word, start: $0.start, end: $0.end)
        }
        let segments = (response.results.utterances ?? []).map {
            TranscriptionSegment(text: $0.transcript, start: $0.start, end: $0.end)
        }
        return TranscriptionResult(
            text: alternative.transcript,
            language: channel.detectedLanguage ?? requestedLanguage,
            words: words,
            segments: segments
        )
    }

    private struct Response: Decodable {
        struct Results: Decodable {
            let channels: [Channel]
            let utterances: [Utterance]?
        }
        struct Channel: Decodable {
            let alternatives: [Alternative]
            let detectedLanguage: String?
            enum CodingKeys: String, CodingKey { case alternatives, detectedLanguage = "detected_language" }
        }
        struct Alternative: Decodable {
            let transcript: String
            let words: [Word]
        }
        struct Word: Decodable {
            let word: String
            let punctuatedWord: String?
            let start: Double
            let end: Double
            enum CodingKeys: String, CodingKey { case word, start, end, punctuatedWord = "punctuated_word" }
        }
        struct Utterance: Decodable {
            let transcript: String
            let start: Double
            let end: Double
        }
        let results: Results
    }
}
