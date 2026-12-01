import Foundation

public enum CutAggressiveness: String, Sendable, CaseIterable {
    case tight, balanced, loose
    public var keptGapMs: Double { switch self { case .tight: 60; case .balanced: 150; case .loose: 320 } }
}

public enum WordCutPlanner {
    public struct Word: Equatable {
        public let startFrame: Int, endFrame: Int, selected: Bool

        public init(startFrame: Int, endFrame: Int, selected: Bool) {
            self.startFrame = startFrame
            self.endFrame = endFrame
            self.selected = selected
        }
    }

    /// One planned cut and how far each edge may move without eating a kept word.
    public struct Cut: Equatable {
        public var range: FrameRange
        public let startWindow: ClosedRange<Int>
        public let endWindow: ClosedRange<Int>
    }

    public static func cutRanges(words: [Word], clipStart: Int, clipEnd: Int, keepGapFrames: Int) -> [FrameRange] {
        RippleEngine.mergeRanges(
            cuts(words: words, clipStart: clipStart, clipEnd: clipEnd, keepGapFrames: keepGapFrames, slackFrames: 0)
                .map(\.range)
        )
    }

    /// `slackFrames` lets an edge move into the removed run, never into a kept word.
    public static func cuts(words: [Word], clipStart: Int, clipEnd: Int, keepGapFrames: Int, slackFrames: Int) -> [Cut] {
        let words = words.filter { $0.endFrame > $0.startFrame }
        guard clipEnd > clipStart, !words.isEmpty else { return [] }
        let half = max(0, keepGapFrames / 2)
        var cuts: [Cut] = []
        var k = 0
        while k < words.count {
            guard words[k].selected else { k += 1; continue }
            var l = k
            while l + 1 < words.count, words[l + 1].selected { l += 1 }
            let left = k > 0 ? words[k - 1].endFrame : clipStart
            let right = l + 1 < words.count ? words[l + 1].startFrame : clipEnd
            let runStart = words[k].startFrame, runEnd = words[l].endFrame
            let keepBefore = min(max(0, runStart - left), half)
            let keepAfter = min(max(0, right - runEnd), half)
            let start = max(clipStart, min(left + keepBefore, runStart))
            let end = min(clipEnd, max(runEnd, right - keepAfter))
            if end > start {
                let mid = (start + end) / 2
                let startLow = min(start, max(clipStart, left))
                let startHigh = max(start, min(runStart + slackFrames, mid))
                let endLow = min(end, max(runEnd - slackFrames, mid + 1))
                let endHigh = max(end, min(clipEnd, right))
                cuts.append(Cut(
                    range: FrameRange(start: start, end: end),
                    startWindow: startLow...startHigh,
                    endWindow: endLow...endHigh
                ))
            }
            k = l + 1
        }
        return cuts
    }

    /// Moves each cut edge into a real pause: a quiet run of at least `pauseFrames` within `reachFrames`,
    /// else the nearest quiet frame inside its window. Word timings can be off by a few hundred
    /// milliseconds, so the pause search ignores them. `loudness` is one value per timeline frame from `loudnessStart`.
    public static func snapToQuiet(
        _ cuts: [Cut], loudness: [Float], loudnessStart: Int, reachFrames: Int, pauseFrames: Int
    ) -> [FrameRange] {
        guard let quiet = DialogueLoudness.quietThreshold(loudness) else {
            return RippleEngine.mergeRanges(cuts.map(\.range))
        }

        // Pause runs as half-open timeline frame ranges.
        var pauses: [Range<Int>] = []
        var runStart: Int?
        for (i, value) in loudness.enumerated() {
            if value <= quiet {
                if runStart == nil { runStart = i }
            } else if let start = runStart {
                if i - start >= pauseFrames { pauses.append((loudnessStart + start)..<(loudnessStart + i)) }
                runStart = nil
            }
        }
        if let start = runStart, loudness.count - start >= pauseFrames {
            pauses.append((loudnessStart + start)..<(loudnessStart + loudness.count))
        }

        // A cut inside a pause, at its middle when the pause is in reach; `allowed` keeps the edge on its side of the cut.
        func inPause(_ edge: Int, allowed: Range<Int>) -> Int? {
            if pauses.contains(where: { $0.lowerBound < edge && edge < $0.upperBound }) { return edge }
            let reachable = pauses.filter {
                $0.lowerBound < edge + reachFrames && $0.upperBound > edge - reachFrames
                    && allowed.contains(($0.lowerBound + $0.upperBound) / 2)
            }
            let nearest = reachable.min { distance($0, edge) < distance($1, edge) }
            return nearest.map { ($0.lowerBound + $0.upperBound) / 2 }
        }
        func distance(_ pause: Range<Int>, _ edge: Int) -> Int {
            edge < pause.lowerBound ? pause.lowerBound - edge : max(0, edge - (pause.upperBound - 1))
        }

        // Loudness across a cut boundary: the frame before it and the frame after it.
        func level(at frame: Int) -> Float? {
            let i = frame - loudnessStart
            guard i >= 1, i < loudness.count else { return nil }
            return max(loudness[i - 1], loudness[i])
        }
        func snapped(_ edge: Int, in window: ClosedRange<Int>, allowed: Range<Int>) -> Int {
            if let pause = inPause(edge, allowed: allowed) { return pause }
            guard let current = level(at: edge), current > quiet else { return edge }
            let candidates: [(frame: Int, level: Float)] = window.compactMap { frame in
                level(at: frame).map { (frame, $0) }
            }
            let nearestQuiet = candidates
                .filter { $0.level <= quiet }
                .min { abs($0.frame - edge) < abs($1.frame - edge) }
            if let nearestQuiet { return nearestQuiet.frame }
            guard let quietest = candidates.min(by: { $0.level < $1.level }), quietest.level < current else { return edge }
            return quietest.frame
        }
        return RippleEngine.mergeRanges(cuts.compactMap { cut in
            let start = snapped(cut.range.start, in: cut.startWindow, allowed: Int.min..<cut.range.end)
            let end = snapped(cut.range.end, in: cut.endWindow, allowed: (cut.range.start + 1)..<Int.max)
            return end > start ? FrameRange(start: start, end: end) : cut.range
        })
    }
}
