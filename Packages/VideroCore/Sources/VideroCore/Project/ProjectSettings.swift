import Foundation

/// The project's frame rate and the active timeline's canvas size.
public struct TimelineSettings: Equatable, Sendable {
    public var fps: Int
    public var width: Int
    public var height: Int

    public init(fps: Int, width: Int, height: Int) {
        self.fps = fps
        self.width = width
        self.height = height
    }

    public init(_ timeline: Timeline) {
        self.init(fps: timeline.fps, width: timeline.width, height: timeline.height)
    }
}

/// How placing media should change the project settings.
public enum SettingsAdoption: Equatable, Sendable {
    case keep
    /// A never-configured timeline takes the first video's settings silently.
    case configure(TimelineSettings)
    /// An empty configured timeline differs from the first video; the editor asks before applying.
    case mismatch(TimelineSettings)

    public static func forPlacing(_ media: [MediaInfo], on timeline: Timeline, timelines: [Timeline], adoptFPS: Bool) -> SettingsAdoption {
        guard let firstVideo = media.first(where: { $0.type == .video }) else { return .keep }
        let canAdoptFPS = adoptFPS && timelines.allSatisfy { $0.tracks.allSatisfy { $0.clips.isEmpty } }
        let fps = canAdoptFPS ? (firstVideo.roundedFPS ?? timeline.fps) : timeline.fps
        let adopted = TimelineSettings(fps: fps, width: firstVideo.sourceWidth ?? timeline.width, height: firstVideo.sourceHeight ?? timeline.height)
        if !timeline.settingsConfigured { return .configure(adopted) }
        guard timeline.tracks.allSatisfy({ $0.clips.isEmpty }) else { return .keep }
        let fpsMismatch = canAdoptFPS && firstVideo.roundedFPS != nil && firstVideo.roundedFPS != timeline.fps
        let resolutionMismatch = (firstVideo.sourceWidth != nil && firstVideo.sourceWidth != timeline.width)
            || (firstVideo.sourceHeight != nil && firstVideo.sourceHeight != timeline.height)
        return fpsMismatch || resolutionMismatch ? .mismatch(adopted) : .keep
    }
}

extension MediaInfo {
    /// Whole frames per second, or nil when the source rate is unknown or unusable.
    public var roundedFPS: Int? {
        guard let sourceFPS, sourceFPS.isFinite else { return nil }
        let rounded = sourceFPS.rounded()
        return rounded >= 1 && rounded <= 1_000 ? Int(rounded) : nil
    }
}

extension Clip {
    /// Pixel size of what the clip shows: its media's, or a nested timeline's canvas.
    public func sourceDimensions(media: MediaInfo?, resolveTimeline: (String) -> Timeline?) -> (width: Int, height: Int)? {
        if let width = media?.sourceWidth, let height = media?.sourceHeight, width > 0, height > 0 {
            return (width, height)
        }
        if sourceClipType == .sequence, let child = resolveTimeline(mediaRef), child.width > 0, child.height > 0 {
            return (child.width, child.height)
        }
        return nil
    }
}

extension Array where Element == Timeline {
    /// Applies project settings: a new fps rescales every timeline, a new canvas refits the active timeline's clips.
    /// Returns the frame scale when fps changed, so hosts can rescale their playheads.
    @discardableResult
    public mutating func applySettings(
        _ settings: TimelineSettings,
        activeTimelineId: String,
        sourceDimensions: (Clip) -> (width: Int, height: Int)?
    ) -> Double? {
        guard !isEmpty else { return nil }
        let active = firstIndex { $0.id == activeTimelineId } ?? 0
        let previous = TimelineSettings(self[active])
        var frameScale: Double?
        if settings.fps != previous.fps && previous.fps > 0 && settings.fps > 0 {
            let scale = Double(settings.fps) / Double(previous.fps)
            for index in indices { self[index].rescaleFrames(by: scale) }
            frameScale = scale
        }
        if settings.width != previous.width || settings.height != previous.height {
            self[active].refitClips(from: previous, to: settings, sourceDimensions: sourceDimensions)
        }
        for index in indices {
            self[index].fps = settings.fps
            self[index].settingsConfigured = true
        }
        self[active].width = settings.width
        self[active].height = settings.height
        return frameScale
    }
}

extension Timeline {
    public mutating func rescaleFrames(by scale: Double) {
        for i in markers.indices { markers[i].rescaleFrames(by: scale) }
        for ti in tracks.indices {
            let clipIndices = tracks[ti].clips.indices.sorted {
                tracks[ti].clips[$0].startFrame < tracks[ti].clips[$1].startFrame
            }
            var previousEnd: Int?
            for ci in clipIndices {
                var clip = tracks[ti].clips[ci]
                let scaledStart = Int((Double(clip.startFrame) * scale).rounded())
                let scaledEnd = Int((Double(clip.endFrame) * scale).rounded())
                clip.startFrame = Swift.max(scaledStart, previousEnd ?? scaledStart)
                clip.durationFrames = Swift.max(1, scaledEnd - clip.startFrame)
                clip.trimStartFrame = Int((Double(clip.trimStartFrame) * scale).rounded())
                clip.trimEndFrame = Int((Double(clip.trimEndFrame) * scale).rounded())
                clip.rescaleKeyframes(by: scale)
                clip.fadeInFrames = Int((Double(clip.fadeInFrames) * scale).rounded())
                clip.fadeOutFrames = Int((Double(clip.fadeOutFrames) * scale).rounded())
                clip.clampKeyframesToDuration()
                clip.clampFadesToDuration()
                tracks[ti].clips[ci] = clip
                previousEnd = clip.endFrame
            }
        }
    }

    /// Keeps visual scale proportional when the canvas aspect changes; auto-fit clips refit to the new canvas.
    mutating func refitClips(from old: TimelineSettings, to new: TimelineSettings, sourceDimensions: (Clip) -> (width: Int, height: Int)?) {
        guard old.width > 0, old.height > 0, new.width > 0, new.height > 0 else { return }
        for ti in tracks.indices {
            for ci in tracks[ti].clips.indices {
                var clip = tracks[ti].clips[ci]
                guard let dims = sourceDimensions(clip) else { continue }
                let sourceAspect = Double(dims.width) / Double(dims.height)
                let oldAspect = sourceAspect / (Double(old.width) / Double(old.height))
                let newAspect = sourceAspect / (Double(new.width) / Double(new.height))
                let oldFit = Transform.fitting(sourceWidth: dims.width, sourceHeight: dims.height, canvasWidth: old.width, canvasHeight: old.height)
                let isAutoFit = abs(clip.transform.width - oldFit.width) < 0.0001 && abs(clip.transform.height - oldFit.height) < 0.0001
                if !(clip.scaleTrack?.isActive ?? false), isAutoFit {
                    let newFit = Transform.fitting(sourceWidth: dims.width, sourceHeight: dims.height, canvasWidth: new.width, canvasHeight: new.height)
                    clip.transform.width = newFit.width
                    clip.transform.height = newFit.height
                } else {
                    let heightScale = oldAspect / newAspect
                    clip.transform.height *= heightScale
                    if var track = clip.scaleTrack, track.isActive {
                        for ki in track.keyframes.indices {
                            track.keyframes[ki].value.b *= heightScale
                        }
                        clip.scaleTrack = track
                    }
                }
                tracks[ti].clips[ci] = clip
            }
        }
    }
}

public struct AspectRatioError: LocalizedError {
    public enum Code: Sendable {
        case invalidFormat
        case resolutionTooSmall
        case resolutionTooLarge
    }

    public let code: Code

    public var errorDescription: String? {
        switch code {
        case .invalidFormat: "Use an aspect ratio with two positive numbers, such as 3:2."
        case .resolutionTooSmall: "Resolution must be at least 2 × 2 pixels."
        case .resolutionTooLarge: "Resolution must not exceed 8192 pixels on either edge."
        }
    }
}

public struct CanvasAspectRatio: Equatable, Sendable {
    public let horizontal: Double
    public let vertical: Double

    public init(_ text: String) throws {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let horizontal = Double(parts[0].trimmingCharacters(in: .whitespacesAndNewlines)),
              let vertical = Double(parts[1].trimmingCharacters(in: .whitespacesAndNewlines)),
              horizontal.isFinite, vertical.isFinite, horizontal > 0, vertical > 0,
              (horizontal / vertical).isFinite else {
            throw AspectRatioError(code: .invalidFormat)
        }
        self.horizontal = horizontal
        self.vertical = vertical
    }

    public func resolution(shortEdge: Int) throws -> (width: Int, height: Int) {
        guard shortEdge >= 2 else {
            throw AspectRatioError(code: .resolutionTooSmall)
        }
        let ratio = horizontal / vertical
        let short = shortEdge.isMultiple(of: 2) ? shortEdge : shortEdge + 1
        let longValue = Double(short) * Swift.max(ratio, 1 / ratio)
        guard longValue <= 8_192 else {
            throw AspectRatioError(code: .resolutionTooLarge)
        }
        let long = Int((longValue / 2).rounded()) * 2
        return ratio >= 1 ? (long, short) : (short, long)
    }

    public static func displayLabel(width: Int, height: Int) -> String {
        guard width > 0, height > 0 else { return "—" }
        var a = width
        var b = height
        while b != 0 { (a, b) = (b, a % b) }
        let reducedWidth = width / a
        let reducedHeight = height / a
        if Swift.max(reducedWidth, reducedHeight) <= 100 {
            return "\(reducedWidth):\(reducedHeight)"
        }
        let ratio = Double(width) / Double(height)
        return ratio >= 1
            ? "\((ratio * 100).rounded() / 100):1"
            : "1:\(((1 / ratio) * 100).rounded() / 100)"
    }
}

public enum QualityPreset: CaseIterable, Sendable {
    case hd720, fullHD, twoK, fourK

    public var label: String {
        switch self {
        case .hd720: "720p"
        case .fullHD: "1080p"
        case .twoK: "2K"
        case .fourK: "4K"
        }
    }

    public func resolution(currentWidth: Int, currentHeight: Int) -> (width: Int, height: Int) {
        let target = shortEdge
        if currentWidth <= currentHeight {
            return (target, Int(Double(target) * Double(currentHeight) / Double(currentWidth)))
        }
        return (Int(Double(target) * Double(currentWidth) / Double(currentHeight)), target)
    }

    public func matches(width: Int, height: Int) -> Bool {
        min(width, height) == shortEdge
    }

    public var shortEdge: Int {
        switch self {
        case .hd720: 720
        case .fullHD: 1080
        case .twoK: 1440
        case .fourK: 2160
        }
    }
}
