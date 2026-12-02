import Foundation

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
    static func listenURL(preferredLocale: Locale?, censorProfanity: Bool) -> URL {
        Deepgram.listenURL(language: preferredLocale?.identifier(.bcp47), censorProfanity: censorProfanity)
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
        request.timeoutInterval = Deepgram.requestTimeoutSeconds
        request.setValue(Deepgram.authorization(apiKey: apiKey), forHTTPHeaderField: "Authorization")
        request.setValue(Deepgram.audioContentType, forHTTPHeaderField: "Content-Type")
        let (data, response) = try await URLSession.shared.upload(for: request, fromFile: audioURL)
        try check(response, data)
        return try Deepgram.decode(data, requestedLanguage: preferredLocale?.identifier(.bcp47)).offsetting(by: range?.lowerBound ?? 0)
    }

    @concurrent
    static func verify(apiKey: String) async throws {
        var request = URLRequest(url: Deepgram.verifyURL)
        request.setValue(Deepgram.authorization(apiKey: apiKey), forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        try check(response, data)
    }

    private static func check(_ response: URLResponse, _ data: Data) throws {
        guard let http = response as? HTTPURLResponse else { throw DeepgramError.invalidResponse }
        if let error = Deepgram.error(
            status: http.statusCode, body: data, statusText: HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
        ) { throw error }
    }
}
