import Foundation

extension Track {
    /// Audio tracks feed the mix unless muted; visual tracks carry no audio of their own.
    public var mixesAudio: Bool { type == .audio && !muted }

    /// The clips an audio lane plays: in time order, non-empty, skipping any that overlap the one before.
    public var audioLane: [Clip] {
        var previousEnd = Int.min
        return clips
            .sorted { $0.startFrame < $1.startFrame }
            .filter { clip in
                guard !clip.mediaType.isGenerated, clip.durationFrames > 0, clip.startFrame >= previousEnd else { return false }
                previousEnd = clip.endFrame
                return true
            }
    }
}
