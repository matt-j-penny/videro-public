import Foundation

/// Coughs, throat clears and sneezes count as quiet in the waveform pass, so they are cut like pauses.
public enum VocalNoise {
    /// `noises` holds source-second ranges by media ref. Multicam clips are left alone, as another mic may be speaking.
    public static func silencing(
        _ loudness: [String: (start: Int, frames: [Float])],
        clips: [Clip],
        fps: Int,
        noises: [String: [ClosedRange<Double>]]
    ) -> (loudness: [String: (start: Int, frames: [Float])], found: Int) {
        var silenced = loudness
        var found = 0
        for clip in clips where clip.multicamGroupId == nil {
            guard var level = silenced[clip.id], let floor = level.frames.min(),
                  let source = ClipLoudness.sourceRange(of: clip, fps: fps),
                  let ranges = noises[clip.mediaRef] else { continue }
            let framesPerSecond = Double(fps) / clip.speed
            for noise in ranges where noise.overlaps(source) {
                let lo = max(0, Int(((noise.lowerBound - source.lowerBound) * framesPerSecond).rounded(.down)))
                let hi = min(level.frames.count, Int(((noise.upperBound - source.lowerBound) * framesPerSecond).rounded(.up)))
                guard lo < hi else { continue }
                for frame in lo..<hi { level.frames[frame] = floor }
                found += 1
            }
            silenced[clip.id] = level
        }
        return (silenced, found)
    }
}
