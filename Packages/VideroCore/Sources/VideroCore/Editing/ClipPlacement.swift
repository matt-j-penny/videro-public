import Foundation

/// A media library item as editing and agent tools see it; the Mac fills it from MediaAsset, other editors from the manifest.
public struct MediaInfo: Sendable, Equatable {
    public var id: String
    public var type: ClipType
    public var durationSeconds: Double
    public var hasAudio: Bool
    public var sourceWidth: Int?
    public var sourceHeight: Int?
    public var sourceFPS: Double?

    public init(id: String, type: ClipType, durationSeconds: Double, hasAudio: Bool, sourceWidth: Int? = nil, sourceHeight: Int? = nil, sourceFPS: Double? = nil) {
        self.id = id
        self.type = type
        self.durationSeconds = durationSeconds
        self.hasAudio = hasAudio
        self.sourceWidth = sourceWidth
        self.sourceHeight = sourceHeight
        self.sourceFPS = sourceFPS
    }

    public init(entry: MediaManifestEntry) {
        self.init(id: entry.id, type: entry.type, durationSeconds: entry.duration, hasAudio: entry.hasAudio ?? false,
                  sourceWidth: entry.sourceWidth, sourceHeight: entry.sourceHeight, sourceFPS: entry.sourceFPS)
    }
}

extension Transform {
    /// Aspect-fits a source into the canvas; full-frame when the aspects match within tolerance.
    public static func fitting(sourceWidth: Int, sourceHeight: Int, canvasWidth: Int, canvasHeight: Int) -> Transform {
        guard sourceWidth > 0, sourceHeight > 0, canvasWidth > 0, canvasHeight > 0 else { return Transform() }
        let canvasAspect = Double(canvasWidth) / Double(canvasHeight)
        let relativeAspect = (Double(sourceWidth) / Double(sourceHeight)) / canvasAspect
        let sourceAspect = relativeAspect * canvasAspect
        if abs(canvasAspect - sourceAspect) < Defaults.aspectTolerance {
            return Transform()
        }
        if relativeAspect > 1 {
            return Transform(width: 1.0, height: 1.0 / relativeAspect)
        }
        return Transform(width: relativeAspect, height: 1.0)
    }
}

extension Timeline {
    /// Where a track of `type` may go near `requested`: visual tracks above the first audio track, audio at or below it.
    public func partitionedInsertionIndex(for type: ClipType, requested: Int) -> Int {
        let firstAudioIndex = tracks.firstIndex { $0.type == .audio } ?? tracks.count
        let bounded = max(0, min(requested, tracks.count))
        return type == .audio ? max(bounded, firstAudioIndex) : min(bounded, firstAudioIndex)
    }

    @discardableResult
    public mutating func insertTrack(_ track: Track, at requested: Int) -> Int {
        let index = partitionedInsertionIndex(for: track.type, requested: requested)
        tracks.insert(track, at: index)
        return index
    }

    /// First audio track free over `[startFrame, startFrame + duration)`.
    public func availableAudioTrackIndex(startFrame: Int, duration: Int) -> Int? {
        let firstAudioIndex = tracks.firstIndex { $0.type == .audio } ?? tracks.count
        return (firstAudioIndex..<tracks.count).first { index in
            !tracks[index].clips.contains { !($0.endFrame <= startFrame || $0.startFrame >= startFrame + duration) }
        }
    }

    public mutating func resolveOrCreateAudioTrack(startFrame: Int, duration: Int) -> Int {
        availableAudioTrackIndex(startFrame: startFrame, duration: duration)
            ?? insertTrack(Track(type: .audio), at: tracks.count)
    }

    /// Timeline length of media, or of a source-seconds segment of it; at least one frame.
    public func clipDurationFrames(for media: MediaInfo, segment: ClosedRange<Double>? = nil) -> Int {
        let seconds = segment.map { $0.upperBound - $0.lowerBound } ?? media.durationSeconds
        return max(1, secondsToFrame(seconds: seconds, fps: fps))
    }

    /// Places media on a track, plus a linked audio clip for video with sound placed on a video track.
    /// Pass either `sourceSegment` (source seconds) or explicit trim frames.
    @discardableResult
    public mutating func placeClip(
        media: MediaInfo,
        trackIndex: Int,
        startFrame: Int,
        durationFrames: Int,
        addLinkedAudio: Bool = true,
        linkedAudioTrackIndex: Int? = nil,
        sourceSegment: ClosedRange<Double>? = nil,
        trimStartFrame: Int? = nil,
        trimEndFrame: Int? = nil
    ) -> [String] {
        guard tracks.indices.contains(trackIndex) else { return [] }
        let targetIsVideo = tracks[trackIndex].type == .video
        let shouldLink = addLinkedAudio && targetIsVideo && media.hasAudio && (media.type == .video || media.type == .sequence)
        let linkGroupId: String? = shouldLink ? UUID().uuidString : nil
        let trimStart = sourceSegment.map { secondsToFrame(seconds: $0.lowerBound, fps: fps) } ?? 0
        let totalSourceFrames = secondsToFrame(seconds: media.durationSeconds, fps: fps)

        let applyTrim: (inout Clip) -> Void = { clip in
            let consumed = Int((Double(durationFrames) * clip.speed).rounded())
            if sourceSegment != nil {
                clip.trimStartFrame = trimStart
                clip.trimEndFrame = max(0, totalSourceFrames - trimStart - consumed)
            } else {
                let start = max(0, trimStartFrame ?? 0)
                clip.trimStartFrame = start
                if totalSourceFrames > 0 {
                    let remainingTail = max(0, totalSourceFrames - start - consumed)
                    clip.trimEndFrame = min(trimEndFrame ?? remainingTail, remainingTail)
                } else if let trimEndFrame {
                    clip.trimEndFrame = trimEndFrame
                }
            }
        }

        let transform = media.sourceWidth.flatMap { w in
            media.sourceHeight.map { h in Transform.fitting(sourceWidth: w, sourceHeight: h, canvasWidth: width, canvasHeight: height) }
        } ?? Transform()
        var clip = Clip(mediaRef: media.id, mediaType: media.type, sourceClipType: media.type,
                        startFrame: startFrame, durationFrames: durationFrames, transform: transform)
        clip.linkGroupId = linkGroupId
        applyTrim(&clip)
        tracks[trackIndex].clips.append(clip)
        tracks[trackIndex].clips.sort { $0.startFrame < $1.startFrame }
        var ids = [clip.id]

        if let linkGroupId {
            let audioTrackIndex = linkedAudioTrackIndex.flatMap { tracks.indices.contains($0) ? $0 : nil }
                ?? resolveOrCreateAudioTrack(startFrame: startFrame, duration: durationFrames)
            guard tracks.indices.contains(audioTrackIndex) else { return ids }
            var audioClip = Clip(mediaRef: media.id, mediaType: .audio, sourceClipType: media.type,
                                 startFrame: startFrame, durationFrames: durationFrames)
            audioClip.linkGroupId = linkGroupId
            applyTrim(&audioClip)
            tracks[audioTrackIndex].clips.append(audioClip)
            tracks[audioTrackIndex].clips.sort { $0.startFrame < $1.startFrame }
            ids.append(audioClip.id)
        }
        return ids
    }
}
