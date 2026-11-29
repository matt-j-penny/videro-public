import Foundation

/// Checks a cut dialogue track for edit points in loud audio and pauses left behind.
public enum CutAudit {
    public enum Frame: Equatable, Sendable {
        case gap
        case unmeasured
        case level(Float)
    }

    public enum LoudSide: String, Sendable {
        case before, after, both
    }

    public struct LoudCut: Equatable, Sendable {
        public let frame: Int
        public let side: LoudSide

        public init(frame: Int, side: LoudSide) {
            self.frame = frame
            self.side = side
        }
    }

    public struct Report: Equatable, Sendable {
        public let loudCuts: [LoudCut]
        public let pauses: [FrameRange]
    }

    /// `frames` covers timeline frames from 0; `cutFrames` are edit points where one side was trimmed.
    public static func audit(frames: [Frame], cutFrames: [Int], minimumPauseFrames: Int) -> Report? {
        let measured = frames.compactMap { frame -> Float? in
            if case .level(let value) = frame { return value }
            return nil
        }
        guard minimumPauseFrames > 0, let quiet = DialogueLoudness.quietThreshold(measured) else { return nil }

        func isLoud(_ index: Int) -> Bool {
            guard frames.indices.contains(index), case .level(let value) = frames[index] else { return false }
            return value > quiet
        }
        func isQuiet(_ frame: Frame) -> Bool {
            switch frame {
            case .gap: true
            case .unmeasured: false
            case .level(let value): value <= quiet
            }
        }

        let loudCuts = Set(cutFrames).sorted().compactMap { frame -> LoudCut? in
            switch (isLoud(frame - 1), isLoud(frame)) {
            case (true, true): LoudCut(frame: frame, side: .both)
            case (true, false): LoudCut(frame: frame, side: .before)
            case (false, true): LoudCut(frame: frame, side: .after)
            case (false, false): nil
            }
        }

        var pauses: [FrameRange] = []
        var runStart: Int?
        for (index, frame) in frames.enumerated() {
            if isQuiet(frame) {
                if runStart == nil { runStart = index }
            } else if let start = runStart {
                if index - start >= minimumPauseFrames { pauses.append(FrameRange(start: start, end: index)) }
                runStart = nil
            }
        }
        if let start = runStart, frames.count - start >= minimumPauseFrames {
            pauses.append(FrameRange(start: start, end: frames.count))
        }
        return Report(loudCuts: loudCuts, pauses: pauses)
    }
}
