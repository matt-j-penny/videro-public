import Foundation

/// Loudness over time: log1p(RMS × 100) of 16 kHz mono audio per hop.
public struct AudioEnvelope: Sendable, Equatable {
    public let hopSeconds: Double
    public let samples: [Float]

    public init(hopSeconds: Double, samples: [Float]) {
        self.hopSeconds = hopSeconds
        self.samples = samples
    }

    public var duration: Double { Double(samples.count) * hopSeconds }
}

/// A clip's audio loudness per timeline frame, from an envelope of the source span it plays.
public enum ClipLoudness {
    /// The source seconds the clip plays: the span to measure.
    public static func sourceRange(of clip: Clip, fps: Int) -> ClosedRange<Double>? {
        guard fps > 0, clip.durationFrames > 0, clip.speed.isFinite, clip.speed > 0 else { return nil }
        let start = max(0, Double(clip.trimStartFrame) / Double(fps))
        let end = start + Double(clip.durationFrames) * clip.speed / Double(fps)
        guard end.isFinite, end > start else { return nil }
        return start...end
    }

    /// Peak loudness for each timeline frame the clip covers; `envelope` starts at `sourceRange`'s lower bound.
    public static func frames(of clip: Clip, fps: Int, envelope: AudioEnvelope) -> (start: Int, frames: [Float])? {
        frames(of: clip, fps: fps, hopSeconds: envelope.hopSeconds, samples: envelope.samples[...])
    }

    /// Like `frames(of:fps:envelope:)`, from an envelope of the whole source file.
    public static func frames(of clip: Clip, fps: Int, sourceEnvelope: AudioEnvelope) -> (start: Int, frames: [Float])? {
        let hop = sourceEnvelope.hopSeconds
        guard let range = sourceRange(of: clip, fps: fps), hop.isFinite, hop > 0 else { return nil }
        let first = (range.lowerBound / hop).rounded()
        guard first < Double(sourceEnvelope.samples.count) else { return nil }
        return frames(of: clip, fps: fps, hopSeconds: hop, samples: sourceEnvelope.samples[Int(first)...])
    }

    private static func frames(of clip: Clip, fps: Int, hopSeconds: Double, samples: ArraySlice<Float>) -> (start: Int, frames: [Float])? {
        guard sourceRange(of: clip, fps: fps) != nil, !samples.isEmpty,
              hopSeconds.isFinite, hopSeconds > 0 else { return nil }
        let hopsPerFrame = clip.speed / Double(fps) / hopSeconds
        guard hopsPerFrame.isFinite, hopsPerFrame > 0 else { return nil }
        let base = samples.startIndex
        let frames = (0..<clip.durationFrames).map { frame -> Float in
            let lo = min(samples.count - 1, Int(Double(frame) * hopsPerFrame))
            let hi = min(samples.count, max(lo + 1, Int(Double(frame + 1) * hopsPerFrame)))
            return samples[(base + lo)..<(base + hi)].max() ?? 0
        }
        return (clip.startFrame, frames)
    }
}
