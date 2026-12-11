import AVFoundation
import os

/// Runs an export session and cancels it once progress stops, because AVFoundation's audio mixer can deadlock without failing.
enum ExportSessionRunner {
    private enum Outcome {
        case exported
        case observed
    }

    static func run(
        _ session: AVAssetExportSession,
        to url: URL,
        as fileType: AVFileType,
        stallTimeout: Duration,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        nonisolated(unsafe) let session = session
        let lastActivity = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
        try await withThrowingTaskGroup(of: Outcome.self) { group in
            group.addTask {
                try await session.export(to: url, as: fileType)
                return .exported
            }
            group.addTask {
                var lastFraction = -1.0
                for await state in session.states(updateInterval: 0.2) {
                    if Task.isCancelled { break }
                    switch state {
                    case .pending, .waiting:
                        lastActivity.withLock { $0 = .now }
                    case .exporting(let progress):
                        guard progress.fractionCompleted != lastFraction else { continue }
                        lastFraction = progress.fractionCompleted
                        lastActivity.withLock { $0 = .now }
                        onProgress(lastFraction)
                    @unknown default:
                        break
                    }
                }
                return .observed
            }
            group.addTask {
                while true {
                    try await Task.sleep(for: .seconds(1))
                    if lastActivity.withLock({ ContinuousClock.now - $0 }) > stallTimeout {
                        throw ExportError.stalled
                    }
                }
            }
            while let outcome = try await group.next() {
                if outcome == .exported {
                    group.cancelAll()
                    return
                }
            }
        }
    }
}
