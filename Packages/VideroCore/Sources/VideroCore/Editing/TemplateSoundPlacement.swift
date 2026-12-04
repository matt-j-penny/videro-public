import Foundation

/// A template's sound effect, paired with the media asset that holds its file.
public struct TemplateSoundMedia: Sendable, Equatable {
    public let media: MediaInfo
    public let sound: TemplatePage.Sound

    public init(media: MediaInfo, sound: TemplatePage.Sound) {
        self.media = media
        self.sound = sound
    }
}

extension Timeline {
    /// The audio clips linked to template clip `clipId`: its sound effects.
    public func templateSoundClipIds(of clipId: String) -> [String] {
        guard let group = clip(id: clipId)?.linkGroupId else { return [] }
        return tracks.flatMap(\.clips).filter { $0.id != clipId && $0.linkGroupId == group && $0.mediaType == .audio }.map(\.id)
    }

    /// Replaces template clip `clipId`'s sound effects with `sounds`, timed from the template's own start and linked to it.
    /// Sounds that start outside the clip's visible range are left out; ones running past its end are cut there.
    @discardableResult
    public mutating func placeTemplateSounds(_ sounds: [TemplateSoundMedia], forClipId clipId: String) -> [String] {
        let previous = Set(templateSoundClipIds(of: clipId))
        if !previous.isEmpty { _ = removeClips(ids: previous, pruningEmptyTracks: true) }
        guard let template = clip(id: clipId), template.mediaType == .template else { return [] }
        if !previous.isEmpty, linkedPartnerIds(of: clipId).isEmpty {
            modifyClip(id: clipId) { $0.linkGroupId = nil }
        }

        let pageStart = template.startFrame - Int((Double(template.trimStartFrame) / max(template.speed, 0.0001)).rounded())
        var placed: [String] = []
        for item in sounds {
            let start = pageStart + secondsToFrame(seconds: item.sound.startSeconds / max(template.speed, 0.0001), fps: fps)
            guard start >= template.startFrame, start < template.endFrame else { continue }
            let seconds = item.sound.durationSeconds ?? item.media.durationSeconds
            let duration = min(max(1, secondsToFrame(seconds: seconds, fps: fps)), template.endFrame - start)
            let trackIndex = resolveOrCreateAudioTrack(startFrame: start, duration: duration)
            guard let id = placeClip(
                media: item.media,
                trackIndex: trackIndex,
                startFrame: start,
                durationFrames: duration,
                addLinkedAudio: false,
                trimStartFrame: 0
            ).first else { continue }
            modifyClip(id: id) { $0.volume = item.sound.volume }
            placed.append(id)
        }
        guard !placed.isEmpty else { return [] }
        let group = clip(id: clipId)?.linkGroupId ?? UUID().uuidString
        for id in placed + [clipId] {
            modifyClip(id: id) { $0.linkGroupId = group }
        }
        return placed
    }
}
