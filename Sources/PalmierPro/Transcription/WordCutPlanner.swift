import Foundation

enum CutAggressiveness: String, Sendable, CaseIterable {
    case tight, balanced, loose
    var keptGapMs: Double { switch self { case .tight: 60; case .balanced: 150; case .loose: 320 } }
}

enum WordCutPlanner {
    struct Word: Equatable {
        let startFrame: Int, endFrame: Int, selected: Bool
    }

    /// One planned cut and how far each edge may move without eating a kept word.
    struct Cut: Equatable {
        var range: FrameRange
        let startWindow: ClosedRange<Int>
        let endWindow: ClosedRange<Int>
    }

    static func cutRanges(words: [Word], clipStart: Int, clipEnd: Int, keepGapFrames: Int) -> [FrameRange] {
        RippleEngine.mergeRanges(
            cuts(words: words, clipStart: clipStart, clipEnd: clipEnd, keepGapFrames: keepGapFrames, slackFrames: 0)
                .map(\.range)
        )
    }

    /// `slackFrames` lets an edge move into the removed run, never into a kept word.
    static func cuts(words: [Word], clipStart: Int, clipEnd: Int, keepGapFrames: Int, slackFrames: Int) -> [Cut] {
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

    /// Moves cut edges that land in loud audio to the nearest quiet frame inside their window.
    /// `loudness` is one value per timeline frame starting at `loudnessStart`.
    static func snapToQuiet(_ cuts: [Cut], loudness: [Float], loudnessStart: Int) -> [FrameRange] {
        let sorted = loudness.sorted()
        guard let floor = sorted.first, let peak = sorted.last, peak > floor else {
            return RippleEngine.mergeRanges(cuts.map(\.range))
        }
        let noise = sorted[sorted.count / 50]
        let loud = sorted[sorted.count * 95 / 100]
        let quiet = noise + (loud - noise) * 0.25

        // Loudness across a cut boundary: the frame before it and the frame after it.
        func level(at frame: Int) -> Float? {
            let i = frame - loudnessStart
            guard i >= 1, i < loudness.count else { return nil }
            return max(loudness[i - 1], loudness[i])
        }
        func snapped(_ edge: Int, in window: ClosedRange<Int>) -> Int {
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
            let start = snapped(cut.range.start, in: cut.startWindow)
            let end = snapped(cut.range.end, in: cut.endWindow)
            return end > start ? FrameRange(start: start, end: end) : cut.range
        })
    }
}
