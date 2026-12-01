import AVFoundation
import SoundAnalysis

/// Coughs, throat clears and sneezes in a media file, in source seconds, from Apple's built-in sound classifier.
enum VocalNoiseDetector {
    private static let labels: Set<String> = ["cough", "throat_clearing", "sneeze"]
    private static let minimumConfidence = 0.5
    /// A window that also sounds like speech is left alone, so a word is never taken for a cough.
    private static let maximumSpeechConfidence = 0.5
    private static let windowSeconds = 0.5

    // ponytail: analyzes the whole file on every call (~3 s per 12 min); cache by file if tighten_cuts runs feel slow.
    @concurrent
    static func noises(in url: URL) async throws -> [ClosedRange<Double>] {
        let analyzer = try SNAudioFileAnalyzer(url: url)
        let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
        request.windowDuration = CMTime(seconds: windowSeconds, preferredTimescale: 48_000)
        request.overlapFactor = 0.5
        let observer = Observer()
        try analyzer.add(request, withObserver: observer)
        _ = await analyzer.analyze()
        try Task.checkCancellation()
        if let error = observer.error { throw error }
        return observer.ranges
    }

    private final class Observer: NSObject, SNResultsObserving {
        var ranges: [ClosedRange<Double>] = []
        var error: Error?

        func request(_ request: SNRequest, didProduce result: SNResult) {
            guard let result = result as? SNClassificationResult else { return }
            let speech = result.classification(forIdentifier: "speech")?.confidence ?? 0
            guard speech < VocalNoiseDetector.maximumSpeechConfidence,
                  result.classifications.contains(where: {
                      VocalNoiseDetector.labels.contains($0.identifier) && $0.confidence >= VocalNoiseDetector.minimumConfidence
                  }) else { return }
            let start = result.timeRange.start.seconds, end = result.timeRange.end.seconds
            guard start.isFinite, end.isFinite, end > start else { return }
            if let last = ranges.last, start <= last.upperBound {
                ranges[ranges.count - 1] = last.lowerBound...max(last.upperBound, end)
            } else {
                ranges.append(start...end)
            }
        }

        func request(_ request: SNRequest, didFailWithError error: Error) {
            self.error = error
        }
    }
}
