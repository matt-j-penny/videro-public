import Foundation

enum DeepgramError: LocalizedError {
    case rejectedKey
    case requestFailed(status: Int, message: String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .rejectedKey: "Deepgram rejected the API key."
        case .requestFailed(let status, let message): "Deepgram returned HTTP \(status): \(message)"
        case .invalidResponse: "Deepgram returned an unreadable response."
        }
    }
}

/// The user's Deepgram API key. When one is stored, transcription runs on Deepgram before falling back to on-device.
enum DeepgramConnection {
    private static let account = "deepgram-api-key"

    @concurrent
    static func apiKey() async -> String? {
        #if DEBUG
        if let value = ProcessInfo.processInfo.environment["DEEPGRAM_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !value.isEmpty { return value }
        #endif
        return KeychainStore.load(account: account)
    }

    /// Stores the key only after Deepgram accepts it.
    @concurrent
    static func connect(_ key: String) async throws {
        try await DeepgramTranscriber.verify(apiKey: key)
        KeychainStore.save(key, account: account)
    }

    @concurrent
    static func disconnect() async {
        KeychainStore.delete(account: account)
    }
}

/// Word-timed transcription through Deepgram's pre-recorded API, kept verbatim (fillers and repeats included).
enum DeepgramTranscriber {
    private static let baseURL = URL(string: "https://api.deepgram.com/v1")!
    private static let requestTimeout: TimeInterval = 900

    static func listenURL(preferredLocale: Locale?, censorProfanity: Bool) -> URL {
        var items = [
            URLQueryItem(name: "model", value: "nova-2"),
            URLQueryItem(name: "smart_format", value: "true"),
            URLQueryItem(name: "punctuate", value: "true"),
            URLQueryItem(name: "paragraphs", value: "true"),
            URLQueryItem(name: "utterances", value: "true"),
            URLQueryItem(name: "filler_words", value: "true"),
        ]
        if let preferredLocale {
            items.append(URLQueryItem(name: "language", value: preferredLocale.identifier(.bcp47)))
        } else {
            items.append(URLQueryItem(name: "detect_language", value: "true"))
        }
        if censorProfanity { items.append(URLQueryItem(name: "profanity_filter", value: "true")) }
        var components = URLComponents(url: baseURL.appending(path: "listen"), resolvingAgainstBaseURL: false)!
        components.queryItems = items
        return components.url!
    }

    /// Transcribes `url`'s audio, or only `range` of it, with timestamps in source seconds.
    @concurrent
    static func transcribe(
        url: URL, range: ClosedRange<Double>?, preferredLocale: Locale?, censorProfanity: Bool, apiKey: String
    ) async throws -> TranscriptionResult {
        // ponytail: uploads 16 kHz mono WAV (~115 MB/hour); encode AAC first if uploads get slow.
        let audioURL = try await Transcription.extractAudioTrack(from: url, range: range, fileExtension: "wav")
        defer { try? FileManager.default.removeItem(at: audioURL) }
        var request = URLRequest(url: listenURL(preferredLocale: preferredLocale, censorProfanity: censorProfanity))
        request.httpMethod = "POST"
        request.timeoutInterval = requestTimeout
        request.setValue("Token \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await URLSession.shared.upload(for: request, fromFile: audioURL)
        try check(response, data)
        return try decode(data, requestedLanguage: preferredLocale?.identifier(.bcp47)).offsetting(by: range?.lowerBound ?? 0)
    }

    @concurrent
    static func verify(apiKey: String) async throws {
        var request = URLRequest(url: baseURL.appending(path: "projects"))
        request.setValue("Token \(apiKey)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        try check(response, data)
    }

    private static func check(_ response: URLResponse, _ data: Data) throws {
        guard let http = response as? HTTPURLResponse else { throw DeepgramError.invalidResponse }
        switch http.statusCode {
        case 200..<300: return
        case 401, 403: throw DeepgramError.rejectedKey
        default:
            let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let message = (body?["err_msg"] as? String) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw DeepgramError.requestFailed(status: http.statusCode, message: message)
        }
    }

    static func decode(_ data: Data, requestedLanguage: String?) throws -> TranscriptionResult {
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
