import AVFoundation
#if BUNDLED_SPEECH
import SpeechVAD
#endif

/// Silero VAD speech detection; results cache as JSON sidecars keyed to the source file (AudioEnhancer's scheme).
enum VoiceActivity {
    static let cache = DiskCache(named: "AudioAnalysis")
    private static let sampleRate = SpeechActivity.sampleRate

    static func analysis(for sourceURL: URL, mediaRef: String) async throws -> SpeechActivity.Analysis {
        if let cached = cachedAnalysis(for: sourceURL, mediaRef: mediaRef) { return cached }
        #if BUNDLED_SPEECH
        try await pipelineGate.wait()
        defer { Task { await pipelineGate.signal() } }
        let samples: [Float]
        do {
            samples = try await AudioTrackReader.readMonoFloats(from: sourceURL, sampleRate: Double(sampleRate))
        } catch AudioTrackReader.ReadError.noAudioTrack(_) {
            return cacheNoAudioAnalysis(for: sourceURL, mediaRef: mediaRef)
        }
        let analysis = try await modelBox.analyze(samples: samples)
        cache(analysis, for: sourceURL, mediaRef: mediaRef)
        return analysis
        #else
        throw MLXRuntime.Unavailable()
        #endif
    }

    #if BUNDLED_SPEECH
    private static let modelBox = ModelBox()

    /// Silero is not thread-safe; the actor serializes model use.
    private actor ModelBox {
        private var model: SileroVADModel?
        private var modelLoadFailure: (any Error)?

        func analyze(samples: [Float]) async throws -> SpeechActivity.Analysis {
            guard !samples.isEmpty else { return SpeechActivity.Analysis(chunkCount: 0, segments: []) }
            try await MLXRuntime.beginInference()
            defer { MLXRuntime.endInference() }

            // .mlx pinned: the CoreML engine soft-fails per chunk on ANE errors, caching empty segments as truth.
            let vad: SileroVADModel
            if let model {
                vad = model
            } else {
                if let modelLoadFailure { throw modelLoadFailure }
                do {
                    vad = try await SileroVADModel.fromPretrained(engine: .mlx)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    modelLoadFailure = error
                    throw error
                }
                model = vad
            }
            let chunkCount = (samples.count + SileroVADModel.chunkSize - 1) / SileroVADModel.chunkSize
            let segments = try detectSpeech(vad: vad, samples: samples)
            return SpeechActivity.Analysis(
                chunkCount: chunkCount,
                segments: segments
            )
        }

        private func detectSpeech(vad: SileroVADModel, samples: [Float]) throws -> [SpeechActivity.Span] {
            vad.resetState()
            var probabilities: [Float] = []
            for offset in stride(from: 0, to: samples.count, by: SileroVADModel.chunkSize) {
                try Task.checkCancellation()
                guard !MLXRuntime.shouldStop else { throw CancellationError() }
                let end = min(offset + SileroVADModel.chunkSize, samples.count)
                var chunk = Array(samples[offset..<end])
                chunk.append(contentsOf: repeatElement(0, count: SileroVADModel.chunkSize - chunk.count))
                probabilities.append(vad.processChunk(chunk))
            }
            var config = VADConfig.sileroDefault
            let chunkDuration = Float(SileroVADModel.chunkSize) / Float(SileroVADModel.sampleRate)
            config.windowDuration = Float(probabilities.count) * chunkDuration
            let pipeline = VADPipeline(
                config: config, sampleRate: SileroVADModel.sampleRate, framesPerChunk: probabilities.count
            )
            return pipeline.binarize(probs: probabilities).map {
                SpeechActivity.Span(start: Double($0.startTime), end: Double($0.endTime))
            }
        }
    }

    /// Two in flight: one file decodes while the previous one runs inference in the
    /// (serial) model actor, with memory bounded to two decoded files.
    private static let pipelineGate = AsyncSemaphore(value: 2)
    #endif

    static func cachedAnalysis(for sourceURL: URL, mediaRef: String) -> SpeechActivity.Analysis? {
        guard let data = try? Data(contentsOf: analysisURL(for: sourceURL, mediaRef: mediaRef)) else { return nil }
        return try? JSONDecoder().decode(SpeechActivity.Analysis.self, from: data)
    }

    static func isDamagedMedia(_ error: Error) -> Bool {
        let nsError: NSError
        if let readError = error as? AudioTrackReader.ReadError,
           case .readFailed(_, let underlying) = readError,
           let underlying {
            nsError = underlying
        } else {
            nsError = error as NSError
        }
        return nsError.domain == AVFoundationErrorDomain && nsError.code == -11829
    }

    private static func cache(_ analysis: SpeechActivity.Analysis, for sourceURL: URL, mediaRef: String) {
        let outputURL = analysisURL(for: sourceURL, mediaRef: mediaRef)
        removeStaleCaches(for: mediaRef, keeping: outputURL)
        if let data = try? JSONEncoder().encode(analysis) {
            try? data.write(to: outputURL)
        }
    }

    static func cacheNoAudioAnalysis(for sourceURL: URL, mediaRef: String) -> SpeechActivity.Analysis {
        let analysis = SpeechActivity.Analysis(chunkCount: 0, segments: [])
        cache(analysis, for: sourceURL, mediaRef: mediaRef)
        return analysis
    }

    private static func analysisURL(for sourceURL: URL, mediaRef: String) -> URL {
        cache.directory.appendingPathComponent("\(mediaRef)_\(DiskCache.sizeMtimeTag(for: sourceURL))_vad.json")
    }

    private static func removeStaleCaches(for mediaRef: String, keeping keep: URL) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: cache.directory, includingPropertiesForKeys: nil) else { return }
        for entry in entries where entry.lastPathComponent.hasPrefix("\(mediaRef)_") && entry.lastPathComponent != keep.lastPathComponent {
            try? fm.removeItem(at: entry)
        }
    }
}
