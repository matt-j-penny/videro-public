import Foundation
#if BUNDLED_SPEECH
import ParakeetASR
#endif

/// Owns the optional on-device Parakeet model: install state, download, removal, and inference.
@MainActor
@Observable
final class ParakeetModelStore {
    static let shared = ParakeetModelStore()

    enum State: Equatable {
        case unknown
        case unavailable
        case notInstalled
        case downloading(Double)
        case removing
        case installed
        case failed(String)
    }

    enum ModelError: LocalizedError {
        case unavailable
        case notInstalled

        var errorDescription: String? {
            switch self {
            case .unavailable: "On-device transcription models are not included in this build."
            case .notInstalled: "The transcription model is not downloaded."
            }
        }
    }

    static let displayName = "Parakeet TDT 0.6B v3"
    static let downloadBytes: Int64 = 640_658_405
    static let minimumDuration = 0.25
    nonisolated static let installDirectory = URL.applicationSupportDirectory
        .appending(path: "Videro/TranscriptionModels/parakeet-tdt-0.6b-v3", directoryHint: .isDirectory)

    #if BUNDLED_SPEECH
    private(set) var state: State = .unknown
    @ObservationIgnored private let transcriber = Transcriber()
    #else
    private(set) var state: State = .unavailable
    #endif
    @ObservationIgnored private var downloadTask: Task<Void, Never>?

    private init() {}

    /// Reads install state from disk once; never downloads.
    func refresh() async {
        guard state == .unknown else { return }
        let installed = await Self.isInstalledOnDisk()
        guard state == .unknown else { return }
        state = installed ? .installed : .notInstalled
    }

    func download() {
        #if BUNDLED_SPEECH
        switch state {
        case .notInstalled, .failed: break
        default: return
        }
        state = .downloading(0)
        downloadTask = Task {
            do {
                try await Self.install { fraction in
                    Task { @MainActor in
                        guard case .downloading = self.state else { return }
                        self.state = .downloading(fraction)
                    }
                }
                state = .installed
                Log.transcription.notice("parakeet install ok")
            } catch {
                if Task.isCancelled {
                    state = .notInstalled
                } else {
                    state = .failed(error.localizedDescription)
                    Log.transcription.error("parakeet install failed: \(Log.detail(error))")
                }
            }
            downloadTask = nil
        }
        #endif
    }

    func cancelDownload() {
        downloadTask?.cancel()
    }

    func remove() async {
        #if BUNDLED_SPEECH
        guard state == .installed else { return }
        state = .removing
        await transcriber.unload()
        do {
            try await Self.deleteInstall()
            state = .notInstalled
        } catch {
            state = .failed(error.localizedDescription)
            Log.transcription.error("parakeet remove failed: \(Log.detail(error))")
        }
        #endif
    }

    /// Best-effort warm-up so the first transcription does not pay the model load.
    func prepare() {
        #if BUNDLED_SPEECH
        guard state == .installed else { return }
        let transcriber = transcriber
        Task { try? await transcriber.prepare() }
        #endif
    }

    func transcribe(_ capture: VoiceNoteRecorder.Capture) async throws -> String {
        Log.transcription.notice("voice note samples=\(capture.samples.count) rate=\(capture.sampleRate)")
        // Parakeet's mel preprocessing traps on clips shorter than its FFT padding.
        guard capture.sampleRate > 0,
              Double(capture.samples.count) >= Double(capture.sampleRate) * Self.minimumDuration
        else { return "" }
        #if BUNDLED_SPEECH
        await refresh()
        guard state == .installed else { throw ModelError.notInstalled }
        return try await transcriber.transcribe(capture)
        #else
        throw ModelError.unavailable
        #endif
    }

    @concurrent
    private nonisolated static func isInstalledOnDisk() async -> Bool {
        let fm = FileManager.default
        return ["encoder.mlmodelc", "decoder.mlmodelc", "joint.mlmodelc", "vocab.json"].allSatisfy {
            fm.fileExists(atPath: installDirectory.appending(path: $0).path)
        }
    }

    @concurrent
    private nonisolated static func deleteInstall() async throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: installDirectory.path) else { return }
        try fm.removeItem(at: installDirectory)
    }

    #if BUNDLED_SPEECH
    /// Downloads and loads into a staging folder beside the install, then swaps it in.
    @concurrent
    private nonisolated static func install(progress: @escaping @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        let staging = installDirectory.deletingLastPathComponent()
            .appending(path: ".staging-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: staging) }
        // Hub-style layout so the downloader writes inside staging rather than its shared cache.
        let repoDirectory = staging.appending(path: "models/\(ParakeetASRModel.defaultModelId)", directoryHint: .isDirectory)
        try fm.createDirectory(at: repoDirectory, withIntermediateDirectories: true)
        let model = try await ParakeetASRModel.fromPretrained(cacheDir: repoDirectory) { fraction, _ in
            progress(fraction)
        }
        model.unload()
        try Task.checkCancellation()
        if fm.fileExists(atPath: installDirectory.path) {
            _ = try fm.replaceItemAt(installDirectory, withItemAt: repoDirectory)
        } else {
            try fm.moveItem(at: repoDirectory, to: installDirectory)
        }
    }

    private actor Transcriber {
        private var model: ParakeetASRModel?
        private var loadTask: Task<Void, Error>?

        func prepare() async throws {
            _ = try await loadedModel()
        }

        func transcribe(_ capture: VoiceNoteRecorder.Capture) async throws -> String {
            let model = try await loadedModel()
            try Task.checkCancellation()
            return try model.transcribeAudio(capture.samples, sampleRate: capture.sampleRate)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func unload() async {
            _ = try? await loadTask?.value
            model?.unload()
            model = nil
        }

        private func loadedModel() async throws -> ParakeetASRModel {
            if let model { return model }
            let task = loadTask ?? Task { try await self.load() }
            loadTask = task
            defer { loadTask = nil }
            try await task.value
            guard let model else { throw ModelError.notInstalled }
            return model
        }

        private func load() async throws {
            model = try await ParakeetASRModel.fromPretrained(
                cacheDir: ParakeetModelStore.installDirectory,
                offlineMode: true
            )
        }
    }
    #endif
}
