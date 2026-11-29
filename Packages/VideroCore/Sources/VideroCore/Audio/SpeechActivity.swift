import Foundation

/// Silero VAD speech spans over 512-sample cells at 16 kHz, and the quiet non-speech cells derived from them.
public enum SpeechActivity {
    public static let sampleRate = 16_000
    public static let chunkSize = 512
    public static let chunkDuration = Double(chunkSize) / Double(sampleRate)

    public struct Span: Codable, Equatable, Sendable {
        public let start: Double
        public let end: Double

        public init(start: Double, end: Double) {
            self.start = start
            self.end = end
        }
    }

    public struct Analysis: Codable, Equatable, Sendable {
        /// Number of 32 ms VAD cells spanning the full source duration.
        public let chunkCount: Int
        /// Speech spans in source seconds.
        public let segments: [Span]

        public init(chunkCount: Int, segments: [Span]) {
            self.chunkCount = chunkCount
            self.segments = segments
        }

        /// Per-cell speech flags; index maps uniformly onto the source duration.
        public var mask: [Bool] {
            var mask = [Bool](repeating: false, count: max(0, chunkCount))
            let cells = Double(mask.count)
            for span in segments where span.start.isFinite && span.end.isFinite {
                let lo = Int(min(cells, max(0, span.start / SpeechActivity.chunkDuration)))
                let hi = Int(min(cells, max(0, (span.end / SpeechActivity.chunkDuration).rounded(.up))))
                guard lo < hi else { continue }
                for i in lo..<hi { mask[i] = true }
            }
            return mask
        }
    }

    // Levels are normalized waveform peaks (0 = full scale, 1 = -50 dB or quieter), so 0.04 per 2 dB.
    private static let speechGap: Float = 0.24      // 12 dB
    private static let noSpeechFloor: Float = 0.56  // absolute fallback ≈ -28 dB
    /// Non-speech sound shorter than this inside silence is removed with it (8 cells ≈ 0.26 s).
    private static let sustainedSoundCells = 8

    /// Cells that are non-speech and sit `speechGap` below the file's speech level. Nil until both inputs exist.
    public static func quietNonSpeechMask(speech: [Bool], waveform: [Float]) -> [Bool]? {
        guard !speech.isEmpty, !waveform.isEmpty else { return nil }
        let n = speech.count
        func cellPeak(_ c: Int) -> Float {
            let s0 = c * waveform.count / n
            let s1 = min(waveform.count, max(s0 + 1, (c + 1) * waveform.count / n))
            var peak: Float = 1
            for s in s0..<s1 where waveform[s] < peak { peak = waveform[s] }
            return peak
        }
        func median(_ values: [Float]) -> Float { values.sorted()[values.count / 2] }

        let speechPeaks = (0..<n).filter { speech[$0] }.map(cellPeak)
        let quietFloor = speechPeaks.isEmpty
            ? noSpeechFloor
            : min(0.8, max(0.44, median(speechPeaks) + speechGap))

        var dead = [Bool](repeating: false, count: n)
        var i = 0
        while i < n {
            guard !speech[i] else { i += 1; continue }
            var j = i
            while j < n && !speech[j] { j += 1 }
            // Judge each cell, not the whole gap: a gap holding both silence and sustained sound
            // (music, laughter) loses only its silence. Brief sounds inside silence still go.
            var quiet = (i..<j).map { cellPeak($0) >= quietFloor }
            var k = 0
            while k < quiet.count {
                guard !quiet[k] else { k += 1; continue }
                var l = k
                while l < quiet.count, !quiet[l] { l += 1 }
                let insideSilence = k > 0 && l < quiet.count
                if insideSilence, l - k < sustainedSoundCells {
                    for c in k..<l { quiet[c] = true }
                }
                k = l
            }
            for c in i..<j { dead[c] = quiet[c - i] }
            i = j
        }
        return dead
    }
}
