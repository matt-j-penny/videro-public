import Foundation

public struct RippleInsertSpec: Sendable {
    public var media: MediaInfo
    public var durationFrames: Int
    public var trimStartFrame: Int?
    public var trimEndFrame: Int?

    public init(media: MediaInfo, durationFrames: Int, trimStartFrame: Int? = nil, trimEndFrame: Int? = nil) {
        self.media = media
        self.durationFrames = durationFrames
        self.trimStartFrame = trimStartFrame
        self.trimEndFrame = trimEndFrame
    }
}

public enum RippleInsertOutcome: Sendable {
    case inserted([String])
    case refused(String)
}

extension Timeline {
    /// Tracks a ripple insert on `trackIndex` shifts: the target and every sync-locked track.
    public func rippleInsertShiftingTrackIds(trackIndex: Int) -> Set<String> {
        Set(tracks.indices.filter { $0 == trackIndex || tracks[$0].syncLocked }.map { tracks[$0].id })
    }

    /// Why a manual ripple at `frame` on `shiftingTrackIds` would desync or cut through a multicam group, or nil.
    public func multicamManualRippleViolation(shiftingTrackIds: Set<String>, atFrame frame: Int, groups: [MulticamSource]) -> String? {
        if let reason = multicamAtomicityViolation(shiftingTrackIds: shiftingTrackIds, groups: groups) { return reason }
        for track in tracks where shiftingTrackIds.contains(track.id) {
            if let clip = track.clips.first(where: { $0.multicamGroupId != nil && $0.startFrame < frame && $0.endFrame > frame }),
               let group = groups.first(where: { $0.id == clip.multicamGroupId }) {
                return "Can't ripple through multicam group \"\(group.name)\" — split its clips at the edit point, or remove silence/words to cut time."
            }
        }
        return nil
    }

    /// Opens a gap at `atFrame` on the target track, every sync-locked track and the audio track linked audio lands on,
    /// then places the clips end to end in it.
    public mutating func rippleInsertClips(
        _ specs: [RippleInsertSpec],
        trackIndex: Int,
        atFrame: Int,
        ripplingMarkers: Bool,
        multicamGroups: [MulticamSource]
    ) -> RippleInsertOutcome {
        guard tracks.indices.contains(trackIndex), !specs.isEmpty else { return .inserted([]) }
        if let reason = multicamManualRippleViolation(
            shiftingTrackIds: rippleInsertShiftingTrackIds(trackIndex: trackIndex), atFrame: atFrame, groups: multicamGroups
        ) {
            return .refused(reason)
        }
        let totalPush = specs.reduce(0) { $0 + $1.durationFrames }

        // Pin the linked-audio track before pushing so it ripples too instead of overlapping un-pushed clips.
        let needsLinkedAudio = tracks[trackIndex].type == .video && specs.contains {
            $0.media.hasAudio && ($0.media.type == .video || $0.media.type == .sequence)
        }
        let linkedAudioTrackIndex: Int? = needsLinkedAudio
            ? (tracks.firstIndex { $0.type == .audio } ?? insertTrack(Track(type: .audio), at: tracks.count))
            : nil
        let pushTracks = tracks.indices.filter {
            $0 == trackIndex || $0 == linkedAudioTrackIndex || tracks[$0].syncLocked
        }

        // Split straddlers so their right halves ride the ripple; splitting regroups linked partners too.
        for ti in pushTracks where tracks[ti].clips.contains(where: { $0.startFrame < atFrame && atFrame < $0.endFrame }) {
            _ = splitClips(at: [(trackIndex: ti, atFrame: atFrame)])
        }
        for ti in pushTracks {
            applyShifts(RippleEngine.computeRipplePush(clips: tracks[ti].clips, insertFrame: atFrame, pushAmount: totalPush))
        }
        if ripplingMarkers {
            markers = RippleEngine.rippleMarkers(markers, openingAt: atFrame, by: totalPush)
        }

        var created: [String] = []
        var cursor = atFrame
        for spec in specs {
            created += placeClip(
                media: spec.media, trackIndex: trackIndex,
                startFrame: cursor, durationFrames: spec.durationFrames,
                linkedAudioTrackIndex: linkedAudioTrackIndex,
                trimStartFrame: spec.trimStartFrame, trimEndFrame: spec.trimEndFrame
            )
            cursor += spec.durationFrames
        }
        return .inserted(created)
    }
}
