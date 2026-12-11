import AVFoundation

/// Mixes a composition's audio into one lossless track before export.
/// AVFoundation's offline mixer can deadlock on a many-track mix; a short audio-only pass can be watched and retried, a full render can't.
enum ExportAudioMixdown {
    /// A healthy mixdown reports progress several times a second; the deadlock reports none, about one attempt in three.
    static let stallTimeout: Duration = .seconds(10)
    static let maxAttempts = 5

    /// Replaces the composition's audio tracks with one mixed track and returns the mix file, or nil when there is no audio.
    /// The caller removes the file once the export that reads it has finished.
    static func replaceAudio(in composition: AVMutableComposition, audioMix: AVAudioMix?) async throws -> URL? {
        let audioTracks = composition.tracks(withMediaType: .audio)
        guard !audioTracks.isEmpty else { return nil }
        guard let audioOnly = composition.mutableCopy() as? AVMutableComposition else {
            throw ExportError.audioMixdownFailed
        }
        for track in audioOnly.tracks where track.mediaType != .audio {
            audioOnly.removeTrack(track)
        }
        let mixURL = try await render(audioOnly, audioMix: audioMix)
        do {
            let mixAsset = AVURLAsset(url: mixURL)
            let mixTrack = try await mixAsset.loadTracks(withMediaType: .audio).first
            guard let mixTrack, let target = composition.addMutableTrack(
                withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid
            ) else { throw ExportError.audioMixdownFailed }
            let mixRange = try await mixTrack.load(.timeRange)
            // The encoder pads the file past the mix; anything longer would extend the export.
            let duration = CMTimeMinimum(mixRange.duration, audioOnly.duration)
            try target.insertTimeRange(CMTimeRange(start: mixRange.start, duration: duration), of: mixTrack, at: .zero)
            withExtendedLifetime(mixAsset) {}
            audioTracks.forEach(composition.removeTrack)
            return mixURL
        } catch {
            await removeFile(at: mixURL)
            throw error
        }
    }

    private static func render(_ audioOnly: AVComposition, audioMix: AVAudioMix?) async throws -> URL {
        for attempt in 1...maxAttempts {
            try Task.checkCancellation()
            guard let session = AVAssetExportSession(asset: audioOnly, presetName: AVAssetExportPresetAppleProRes422LPCM) else {
                throw ExportError.unsupportedPreset
            }
            session.audioMix = audioMix
            session.audioTimePitchAlgorithm = CompositionBuilder.audioTimePitchAlgorithm
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("videro-export-audio-\(UUID().uuidString).mov")
            do {
                try await ExportSessionRunner.run(session, to: url, as: .mov, stallTimeout: stallTimeout, onProgress: { _ in })
                Log.export.notice("audio mixdown ok attempt=\(attempt)")
                return url
            } catch ExportError.stalled where attempt < maxAttempts {
                Log.export.warning("audio mixdown stalled attempt=\(attempt); retrying")
                await removeFile(at: url)
            } catch {
                await removeFile(at: url)
                throw error
            }
        }
        throw ExportError.stalled
    }

    @concurrent
    static func removeFile(at url: URL) async {
        do {
            try FileManager.default.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {
        } catch {
            Log.export.warning("audio mixdown cleanup failed: \(Log.detail(error))")
        }
    }
}
