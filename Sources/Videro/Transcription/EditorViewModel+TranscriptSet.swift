import Foundation

extension EditorViewModel {
    /// Source transcripts for every media file the session reads. Without `transcribing`, only cached transcripts are used and the rest are skipped.
    func transcriptSet(for session: TranscriptSession, transcribing: Bool = true) async throws -> TranscriptSet {
        let assetsById = Dictionary(mediaAssets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let sources = session.mediaRefs(in: agentProjectState).compactMap { ref in
            assetsById[ref].map { (ref: ref, url: $0.url, isVideo: $0.type == .video) }
        }
        let preferredLocale = session.language.map(Locale.init(identifier:))
        let outcomes = await withTaskGroup(of: (String, URL, Result<TranscriptionResult, Error>).self) { group in
            for source in sources {
                group.addTask {
                    do {
                        let cache = TranscriptCache.shared
                        let transcript = transcribing
                            ? try await cache.transcript(for: source.url, isVideo: source.isVideo, range: nil, preferredLocale: preferredLocale)
                            : await cache.cachedTranscript(for: source.url, range: nil)
                        guard let transcript else { throw TranscriptSetError.notTranscribed }
                        return (source.ref, source.url, .success(transcript))
                    } catch {
                        return (source.ref, source.url, .failure(error))
                    }
                }
            }
            var collected: [(String, URL, Result<TranscriptionResult, Error>)] = []
            for await outcome in group { collected.append(outcome) }
            return collected
        }
        try Task.checkCancellation()

        var set = TranscriptSet(results: [:], skipped: [])
        for (ref, url, outcome) in outcomes {
            switch outcome {
            case .success(let transcript): set.results[ref] = transcript
            case .failure(let error): set.skipped.append(["file": url.lastPathComponent, "reason": error.localizedDescription])
            }
        }
        return set
    }
}

enum TranscriptSetError: LocalizedError {
    case notTranscribed

    var errorDescription: String? { "Not transcribed yet." }
}
