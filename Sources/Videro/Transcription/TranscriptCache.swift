import CryptoKit
import Foundation

/// Disk + memory cache for local and cloud transcripts, keyed by file identity so edits invalidate naturally.
actor TranscriptCache {
    static let shared = TranscriptCache()
    static let directory = FileManager.default
        .urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("\(Log.subsystem)/Transcripts", isDirectory: true)

    private var memory: [String: TranscriptionResult] = [:]
    private static let memoryMax = 4

    func transcript(for url: URL, isVideo: Bool, range: ClosedRange<Double>?, preferredLocale: Locale? = nil) async throws -> TranscriptionResult {
        try Task.checkCancellation()
        // When a locale is forced, bypass the cache — locale variants must not overwrite the auto-detected entry.
        if let preferredLocale {
            return isVideo
                ? try await Transcription.transcribeVideoAudio(videoURL: url, preferredLocale: preferredLocale, sourceRange: range)
                : try await Transcription.transcribe(fileURL: url, preferredLocale: preferredLocale, sourceRange: range)
        }
        // Cache full transcripts only; windowed calls filter the cached result for consistency.
        let full: TranscriptionResult
        if let key = Self.key(for: url) {
            full = try await cachedOrTranscribed(url: url, isVideo: isVideo, key: key)
        } else {
            full = isVideo
                ? try await Transcription.transcribeVideoAudio(videoURL: url)
                : try await Transcription.transcribe(fileURL: url)
        }
        try Task.checkCancellation()
        return range.map { Self.filter(full, to: $0) } ?? full
    }

    /// A Deepgram transcript wins; an on-device one is used only while Deepgram is unavailable.
    private func cachedOrTranscribed(url: URL, isVideo: Bool, key: String) async throws -> TranscriptionResult {
        let deepgramKey = Self.deepgramKey(key)
        if let cached = cached(deepgramKey) { return cached }
        if let result = try await Transcription.deepgramTranscript(url: url, range: nil, preferredLocale: nil, censorProfanity: false) {
            store(result, key: deepgramKey)
            return result
        }
        if let cached = cached(key) { return cached }
        let result = isVideo
            ? try await Transcription.transcribeVideoAudioOnDevice(videoURL: url)
            : try await Transcription.transcribeOnDevice(fileURL: url)
        try Task.checkCancellation()
        store(result, key: key)
        return result
    }

    func cachedTranscript(
        for url: URL,
        range: ClosedRange<Double>?
    ) -> TranscriptionResult? {
        guard let key = Self.key(for: url), let full = cached(Self.deepgramKey(key)) ?? cached(key) else { return nil }
        return range.map { Self.filter(full, to: $0) } ?? full
    }

    nonisolated static func hasCachedOnDisk(for url: URL) -> Bool {
        guard let key = key(for: url) else { return false }
        return [deepgramKey(key), key].contains { FileManager.default.fileExists(atPath: diskURL($0).path) }
    }

    /// Disk-only read
    nonisolated static func cachedOnDisk(for url: URL) -> TranscriptionResult? {
        guard let key = key(for: url),
              let data = (try? Data(contentsOf: diskURL(deepgramKey(key)))) ?? (try? Data(contentsOf: diskURL(key))) else { return nil }
        return try? JSONDecoder().decode(TranscriptionResult.self, from: data)
    }

    static func filter(_ r: TranscriptionResult, to range: ClosedRange<Double>) -> TranscriptionResult {
        let segments = r.segments.filter { $0.end > range.lowerBound && $0.start < range.upperBound }
        let words = r.words.filter { w in
            guard let s = w.start, let e = w.end else { return false }
            return e > range.lowerBound && s < range.upperBound
        }
        return TranscriptionResult(
            text: segments.map(\.text).joined(separator: " "),
            language: r.language,
            words: words,
            segments: segments
        )
    }

    /// Drop in-memory entries so a disk clear isn't shadowed by the memory cache.
    func clearMemory() { memory.removeAll() }

    private func cached(_ key: String) -> TranscriptionResult? {
        if let r = memory[key] { return r }
        guard let data = try? Data(contentsOf: Self.diskURL(key)),
              let r = try? JSONDecoder().decode(TranscriptionResult.self, from: data) else { return nil }
        remember(r, key: key)
        return r
    }

    private func store(_ result: TranscriptionResult, key: String) {
        remember(result, key: key)
        try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(result) {
            try? data.write(to: Self.diskURL(key))
        }
    }

    private func remember(_ result: TranscriptionResult, key: String) {
        if memory.count >= Self.memoryMax { memory.removeAll() }
        memory[key] = result
    }

    private static func deepgramKey(_ key: String) -> String { "\(key)-deepgram" }

    private static func diskURL(_ key: String) -> URL {
        directory.appendingPathComponent("\(key).json")
    }

    private static func key(for url: URL) -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value,
              let mtime = attrs[.modificationDate] as? Date else { return nil }
        let base = "\(url.path)|\(mtime.timeIntervalSince1970)|\(size)"
        return SHA256.hash(data: Data(base.utf8)).map { String(format: "%02x", $0) }.joined().prefix(32).description
    }
}

extension TranscriptSearch {
    /// Searches the transcripts cached on disk for `assets`.
    static func search(query: String, assets: [(id: String, url: URL)], limit: Int = 20) -> [Hit] {
        let urls = Dictionary(assets.map { ($0.id, $0.url) }, uniquingKeysWith: { first, _ in first })
        return search(query: query, assetIds: assets.map(\.id), limit: limit) { urls[$0].flatMap(TranscriptCache.cachedOnDisk(for:)) }
    }
}
