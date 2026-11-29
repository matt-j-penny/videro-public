import Foundation

/// Session store for VAD speech masks and derived dead-air spans (32 ms cells).
@MainActor
final class SpeechMaskStore {
    private var speechMasks: [String: [Bool]] = [:]
    private var quietNonSpeechMasks: [String: [Bool]] = [:]
    private var deadAirMasks: [String: (settings: SilenceRemovalSettings, mask: [Bool])] = [:]
    private var failed: Set<String> = []
    private var epoch: [String: Int] = [:]
    private var inFlight: Set<String> = [] {
        didSet { if inFlight.count != oldValue.count { onAnalyzingCountChange?(inFlight.count) } }
    }

    var onAnalyzingCountChange: ((Int) -> Void)?
    var onMaskReady: (() -> Void)?

    func generate(for asset: MediaAsset) {
        let key = asset.id
        guard speechMasks[key] == nil, !inFlight.contains(key), !failed.contains(key) else { return }
        inFlight.insert(key)
        let startEpoch = epoch[key, default: 0]

        let url = asset.url
        Task.detached(priority: .utility) { [weak self] in
            var mask: [Bool]?
            do {
                let analysis = try await VoiceActivity.analysis(for: url, mediaRef: key)
                mask = analysis.mask
                Log.preview.notice("vad ok mediaRef=\(key) segments=\(analysis.segments.count) chunks=\(analysis.chunkCount)")
            } catch is CancellationError {
            } catch {
                if VoiceActivity.isDamagedMedia(error) {
                    Log.preview.error(
                        "vad failed mediaRef=\(key): \(Log.detail(error))",
                        telemetry: "VAD media decode failed"
                    )
                } else {
                    Log.preview.info("vad unavailable mediaRef=\(key): \(Log.detail(error))")
                }
            }
            guard let self else { return }
            await MainActor.run { [self] in
                guard self.epoch[key, default: 0] == startEpoch else { return }
                self.inFlight.remove(key)
                if let mask {
                    self.speechMasks[key] = mask
                    self.quietNonSpeechMasks.removeValue(forKey: key)
                    self.deadAirMasks.removeValue(forKey: key)
                    if !mask.isEmpty { self.onMaskReady?() }
                } else {
                    self.failed.insert(key)
                }
            }
        }
    }

    /// Drops all session state so cleared disk caches regenerate.
    func reset() {
        for key in inFlight { epoch[key, default: 0] += 1 }
        inFlight.removeAll()
        speechMasks.removeAll()
        quietNonSpeechMasks.removeAll()
        deadAirMasks.removeAll()
        failed.removeAll()
    }

    func invalidate(_ mediaRef: String) {
        epoch[mediaRef, default: 0] += 1
        inFlight.remove(mediaRef)
        speechMasks.removeValue(forKey: mediaRef)
        quietNonSpeechMasks.removeValue(forKey: mediaRef)
        deadAirMasks.removeValue(forKey: mediaRef)
        failed.remove(mediaRef)
    }

    // MARK: - Dead air

    /// Quiet, non-speech cells before minimum-pause and speech-padding policy is applied.
    nonisolated func quietNonSpeechMask(
        for mediaRef: String,
        samples: [Float]?
    ) -> [Bool]? {
        MainActor.assumeIsolated {
            quietNonSpeechMaskIsolated(for: mediaRef, samples: samples)
        }
    }

    /// Derived lazily once the speech mask and waveform samples both exist.
    nonisolated func deadAirMask(
        for mediaRef: String,
        samples: [Float]?,
        settings: SilenceRemovalSettings
    ) -> [Bool]? {
        MainActor.assumeIsolated {
            if let cached = deadAirMasks[mediaRef], cached.settings == settings { return cached.mask }
            guard let quietNonSpeech = quietNonSpeechMaskIsolated(
                for: mediaRef,
                samples: samples
            ) else { return nil }
            let mask = SilenceRemovalPlanner.removableMask(from: quietNonSpeech, settings: settings)
            deadAirMasks[mediaRef] = (settings, mask)
            return mask
        }
    }

    #if DEBUG
    func installQuietNonSpeechMask(_ mask: [Bool], for mediaRef: String) {
        quietNonSpeechMasks[mediaRef] = mask
        deadAirMasks.removeValue(forKey: mediaRef)
    }
    #endif

    private func quietNonSpeechMaskIsolated(
        for mediaRef: String,
        samples: [Float]?
    ) -> [Bool]? {
        if let cached = quietNonSpeechMasks[mediaRef] { return cached }
        guard let speech = speechMasks[mediaRef], let samples,
              let mask = SpeechActivity.quietNonSpeechMask(speech: speech, waveform: samples) else { return nil }
        quietNonSpeechMasks[mediaRef] = mask
        return mask
    }
}
