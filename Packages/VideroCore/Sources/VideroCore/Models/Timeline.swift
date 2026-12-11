import Foundation

/// Clip location inside track storage.
public struct ClipLocation: Equatable, Sendable {
    public let trackIndex: Int
    public let clipIndex: Int

    public init(trackIndex: Int, clipIndex: Int) {
        self.trackIndex = trackIndex
        self.clipIndex = clipIndex
    }
}

/// Written on tab switch and save, not live — playhead mutates every frame.
public struct TimelineViewState: Codable, Sendable, Equatable {
    public var playheadFrame: Int = 0
    public var zoomScale: Double = Defaults.pixelsPerFrame
    public var scrollOffsetX: Double = 0

    public init(playheadFrame: Int = 0, zoomScale: Double = Defaults.pixelsPerFrame, scrollOffsetX: Double = 0) {
        self.playheadFrame = playheadFrame
        self.zoomScale = zoomScale
        self.scrollOffsetX = scrollOffsetX
    }
}

public struct Timeline: Codable, Sendable, Equatable, Identifiable {
    public var id: String = UUID().uuidString
    public var name: String = "Timeline 1"
    public var fps: Int = 30
    public var width: Int = 1920
    public var height: Int = 1080
    public var settingsConfigured: Bool = false
    public var folderId: String?
    public var tracks: [Track] = []
    public var markers: [TimelineMarker] = []
    public var outputColorSpace: OutputColorSpace = .rec709

    public init(
        id: String = UUID().uuidString,
        name: String = "Timeline 1",
        fps: Int = 30,
        width: Int = 1920,
        height: Int = 1080,
        settingsConfigured: Bool = false,
        folderId: String? = nil,
        tracks: [Track] = [],
        markers: [TimelineMarker] = [],
        outputColorSpace: OutputColorSpace = .rec709
    ) {
        self.id = id
        self.name = name
        self.fps = fps
        self.width = width
        self.height = height
        self.settingsConfigured = settingsConfigured
        self.folderId = folderId
        self.tracks = tracks
        self.markers = markers
        self.outputColorSpace = outputColorSpace
    }

    public var totalFrames: Int {
        var maxFrame = 0
        for track in tracks {
            maxFrame = max(maxFrame, track.endFrame)
        }
        return maxFrame
    }

    public var displayFrames: Int {
        markers.reduce(totalFrames) { result, marker in
            max(result, marker.startFrame + max(1, marker.durationFrames))
        }
    }

    public var hasAudioClips: Bool {
        tracks.contains { $0.type == .audio && !$0.clips.isEmpty }
    }

    /// Reachable nested timelines, breadth-first, deduped, excluding self and filtered by `include`.
    public func reachableTimelines(
        resolve: (String) -> Timeline?,
        maxDepth: Int = Int.max,
        include: (Timeline) -> Bool = { _ in true }
    ) -> [Timeline] {
        var found: [Timeline] = []
        var seen: Set<String> = [id]
        var queue: [(t: Timeline, depth: Int)] = [(self, 0)]
        var i = 0
        while i < queue.count {
            let (t, depth) = queue[i]
            i += 1
            guard depth < maxDepth else { continue }
            for clip in t.tracks.flatMap(\.clips) where clip.sourceClipType == .sequence {
                guard seen.insert(clip.mediaRef).inserted,
                      let child = resolve(clip.mediaRef), include(child) else { continue }
                found.append(child)
                queue.append((child, depth + 1))
            }
        }
        return found
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, fps, width, height, settingsConfigured, folderId, tracks, markers, outputColorSpace
    }
}

extension Timeline {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString,
            name: (try? c.decode(String.self, forKey: .name)) ?? "Timeline 1",
            fps: try c.decode(Int.self, forKey: .fps),
            width: try c.decode(Int.self, forKey: .width),
            height: try c.decode(Int.self, forKey: .height),
            settingsConfigured: (try? c.decode(Bool.self, forKey: .settingsConfigured)) ?? false,
            folderId: try? c.decode(String.self, forKey: .folderId),
            tracks: try c.decode([Track].self, forKey: .tracks),
            markers: (try? c.decode([TimelineMarker].self, forKey: .markers)) ?? [],
            outputColorSpace: (try? c.decode(OutputColorSpace.self, forKey: .outputColorSpace)) ?? .rec709
        )
    }
}

public enum TrackName {
    public static let maximumLength = 80

    public static func normalized(_ rawValue: String?) throws -> String? {
        guard let rawValue else { return nil }
        let value = rawValue.trimmingCharacters(in: .whitespaces)
        guard rawValue.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
              value.count <= maximumLength else {
            throw TrackNameValidationError.invalid
        }
        return value.isEmpty ? nil : value
    }
}

public enum TrackNameValidationError: Error, Equatable {
    case invalid
}

public struct Track: Codable, Sendable, Equatable, Identifiable {
    public var id: String = UUID().uuidString
    public var type: ClipType
    public var name: String?
    public var muted: Bool = false
    public var hidden: Bool = false
    public var syncLocked: Bool = true
    public var clips: [Clip] = []

    public var displayHeight: CGFloat = TrackSize.defaultHeight

    public init(
        id: String = UUID().uuidString,
        type: ClipType,
        name: String? = nil,
        muted: Bool = false,
        hidden: Bool = false,
        syncLocked: Bool = true,
        clips: [Clip] = [],
        displayHeight: CGFloat = TrackSize.defaultHeight
    ) {
        self.id = id
        self.type = type
        self.name = name
        self.muted = muted
        self.hidden = hidden
        self.syncLocked = syncLocked
        self.clips = clips
        self.displayHeight = displayHeight
    }

    public var endFrame: Int {
        var maxFrame = 0
        for clip in clips {
            maxFrame = max(maxFrame, clip.endFrame)
        }
        return maxFrame
    }

    /// Returns IDs of clips forming a contiguous chain starting at `fromEnd`, excluding `excludeId`.
    public func contiguousClipIds(fromEnd: Int, excludeId: String) -> Set<String> {
        var ids = Set<String>()
        var chainEnd = fromEnd
        for c in clips.sorted(by: { $0.startFrame < $1.startFrame }) where c.id != excludeId && c.startFrame >= fromEnd {
            if c.startFrame != chainEnd { break }
            chainEnd = c.endFrame
            ids.insert(c.id)
        }
        return ids
    }

    private enum CodingKeys: String, CodingKey {
        case id, type, name, muted, hidden, syncLocked, clips, displayHeight
    }
}

extension Track {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedName = try? c.decode(String.self, forKey: .name)
        self.init(
            id: (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString,
            type: try c.decode(ClipType.self, forKey: .type),
            name: try? TrackName.normalized(decodedName),
            muted: (try? c.decode(Bool.self, forKey: .muted)) ?? false,
            hidden: (try? c.decode(Bool.self, forKey: .hidden)) ?? false,
            syncLocked: (try? c.decode(Bool.self, forKey: .syncLocked)) ?? true,
            clips: (try? c.decode([Clip].self, forKey: .clips)) ?? [],
            displayHeight: (try? c.decode(CGFloat.self, forKey: .displayHeight))
                .map { min(max($0, TrackSize.minHeight), TrackSize.maxHeight) } ?? TrackSize.defaultHeight
        )
    }
}

public struct Clip: Codable, Sendable, Equatable, Identifiable {
    public var id: String = UUID().uuidString
    public var mediaRef: String
    public var mediaType: ClipType = .video
    // Original media type for derived clips; used for color-coding.
    public var sourceClipType: ClipType = .video
    public var startFrame: Int
    public var durationFrames: Int
    public var trimStartFrame: Int = 0
    public var trimEndFrame: Int = 0
    public var speed: Double = 1.0
    public var volume: Double = 1.0
    public var fadeInFrames: Int = 0
    public var fadeOutFrames: Int = 0
    public var fadeInInterpolation: Interpolation = .linear
    public var fadeOutInterpolation: Interpolation = .linear
    public var opacity: Double = 1.0
    public var transform: Transform = Transform()
    public var crop: Crop = Crop()
    public var edgeRounding: Double = 0
    public var edgeSoftness: Double = 0
    public var linkGroupId: String?
    public var captionGroupId: String?
    public var multicamGroupId: String?

    // Text clips only.
    public var textContent: String?
    public var textStyle: TextStyle?
    public var textAnimation: TextAnimation?
    public var wordTimings: [WordTiming]?
    /// Per-word looks keyed by word index in `textContent`; absent words use the clip's style.
    public var wordStyles: [Int: WordStyle]?
    public var textFillMode: TextFillMode?

    /// Shape clips only.
    public var shape: ClipShape?

    // Keyframe tracks for each animatable property. Nil when no animation exists.
    public var opacityTrack: KeyframeTrack<Double>?
    public var positionTrack: KeyframeTrack<AnimPair>?
    public var scaleTrack: KeyframeTrack<AnimPair>?
    public var rotationTrack: KeyframeTrack<Double>?
    public var cropTrack: KeyframeTrack<Crop>?
    public var volumeTrack: KeyframeTrack<Double>?

    public var effects: [Effect]?

    /// How this clip composites over the tracks below it. nil = normal (source-over).
    public var blendMode: BlendMode?

    /// Shapes that scope effects to part of the frame or cut the clip out; applied after the clip's own effects.
    public var masks: [ClipMask]?

    /// Speed ramp: how the speed varies along the clip around its average, `speed`. nil = constant.
    public var speedCurve: SpeedCurve?

    /// Template clips only: this clip's own edited page; nil plays the media asset's page.
    public var templatePage: String?

    public init(
        id: String = UUID().uuidString,
        mediaRef: String,
        mediaType: ClipType = .video,
        sourceClipType: ClipType = .video,
        startFrame: Int,
        durationFrames: Int,
        trimStartFrame: Int = 0,
        trimEndFrame: Int = 0,
        speed: Double = 1.0,
        volume: Double = 1.0,
        fadeInFrames: Int = 0,
        fadeOutFrames: Int = 0,
        fadeInInterpolation: Interpolation = .linear,
        fadeOutInterpolation: Interpolation = .linear,
        opacity: Double = 1.0,
        transform: Transform = Transform(),
        crop: Crop = Crop(),
        edgeRounding: Double = 0,
        edgeSoftness: Double = 0,
        linkGroupId: String? = nil,
        captionGroupId: String? = nil,
        multicamGroupId: String? = nil,
        textContent: String? = nil,
        textStyle: TextStyle? = nil,
        textAnimation: TextAnimation? = nil,
        wordTimings: [WordTiming]? = nil,
        wordStyles: [Int: WordStyle]? = nil,
        textFillMode: TextFillMode? = nil,
        shape: ClipShape? = nil,
        opacityTrack: KeyframeTrack<Double>? = nil,
        positionTrack: KeyframeTrack<AnimPair>? = nil,
        scaleTrack: KeyframeTrack<AnimPair>? = nil,
        rotationTrack: KeyframeTrack<Double>? = nil,
        cropTrack: KeyframeTrack<Crop>? = nil,
        volumeTrack: KeyframeTrack<Double>? = nil,
        effects: [Effect]? = nil,
        blendMode: BlendMode? = nil,
        masks: [ClipMask]? = nil,
        speedCurve: SpeedCurve? = nil,
        templatePage: String? = nil
    ) {
        self.id = id
        self.mediaRef = mediaRef
        self.mediaType = mediaType
        self.sourceClipType = sourceClipType
        self.startFrame = startFrame
        self.durationFrames = durationFrames
        self.trimStartFrame = trimStartFrame
        self.trimEndFrame = trimEndFrame
        self.speed = speed
        self.volume = volume
        self.fadeInFrames = fadeInFrames
        self.fadeOutFrames = fadeOutFrames
        self.fadeInInterpolation = fadeInInterpolation
        self.fadeOutInterpolation = fadeOutInterpolation
        self.opacity = opacity
        self.transform = transform
        self.crop = crop
        self.edgeRounding = edgeRounding
        self.edgeSoftness = edgeSoftness
        self.linkGroupId = linkGroupId
        self.captionGroupId = captionGroupId
        self.multicamGroupId = multicamGroupId
        self.textContent = textContent
        self.textStyle = textStyle
        self.textAnimation = textAnimation
        self.wordTimings = wordTimings
        self.wordStyles = wordStyles
        self.textFillMode = textFillMode
        self.shape = shape
        self.opacityTrack = opacityTrack
        self.positionTrack = positionTrack
        self.scaleTrack = scaleTrack
        self.rotationTrack = rotationTrack
        self.cropTrack = cropTrack
        self.volumeTrack = volumeTrack
        self.effects = effects
        self.blendMode = blendMode
        self.masks = masks
        self.speedCurve = speedCurve
        self.templatePage = templatePage
    }

    private enum CodingKeys: String, CodingKey {
        case id, mediaRef, mediaType, sourceClipType, startFrame, durationFrames
        case trimStartFrame, trimEndFrame, speed, volume
        case fadeInFrames, fadeOutFrames, fadeInInterpolation, fadeOutInterpolation
        case opacity, transform, crop, edgeRounding, edgeSoftness
        case linkGroupId, captionGroupId, multicamGroupId, textContent, textStyle, textAnimation, wordTimings, wordStyles
        case textFillMode, shape
        case opacityTrack, positionTrack, scaleTrack, rotationTrack, cropTrack, volumeTrack
        case effects, blendMode, masks, speedCurve, templatePage
    }

    /// Frame where this clip ends on the timeline
    public var endFrame: Int { startFrame + durationFrames }

    public var supportsRetiming: Bool { sourceClipType != .sequence }

    /// Source frames consumed by the visible portion
    public var sourceFramesConsumed: Int { Int((Double(durationFrames) * speed).rounded()) }

    /// Total source frames the clip references, including both trims.
    public var sourceDurationFrames: Int { sourceFramesConsumed + trimStartFrame + trimEndFrame }

    /// Convert an absolute timeline frame to the clip-relative offset used by track storage.
    private func keyframeOffset(forFrame frame: Int) -> Int { frame - startFrame }

    public func opacityAt(frame: Int) -> Double {
        let base = rawOpacityAt(frame: frame)
        guard mediaType != .audio, fadeInFrames > 0 || fadeOutFrames > 0 else { return base }
        return base * fadeMultiplier(at: frame)
    }

    /// Authored opacity without the fade envelope
    public func rawOpacityAt(frame: Int) -> Double {
        opacityTrack?.sample(at: keyframeOffset(forFrame: frame), fallback: opacity) ?? opacity
    }

    public func rotationAt(frame: Int) -> Double {
        rotationTrack?.sample(at: keyframeOffset(forFrame: frame), fallback: transform.rotation) ?? transform.rotation
    }

    /// Sampled topLeft (normalized canvas space) at `frame`
    public func topLeftAt(frame: Int) -> (x: Double, y: Double) {
        if let track = positionTrack, track.isActive {
            let p = track.sample(at: keyframeOffset(forFrame: frame), fallback: AnimPair(a: 0, b: 0))
            return (p.a, p.b)
        }
        let c = transform.center
        let sz = sizeAt(frame: frame)
        return (c.x - sz.width / 2, c.y - sz.height / 2)
    }

    /// Sampled (width, height) at `frame`
    public func sizeAt(frame: Int) -> (width: Double, height: Double) {
        let fallback = AnimPair(a: transform.width, b: transform.height)
        let s = scaleTrack?.sample(at: keyframeOffset(forFrame: frame), fallback: fallback) ?? fallback
        return (s.a, s.b)
    }

    public func textScaleAt(frame: Int) -> Double {
        let baseScale = textStyle?.fontScale ?? TextStyle().fontScale
        guard mediaType == .text else { return baseScale }
        guard baseScale.isFinite, baseScale > 0,
              transform.width.isFinite, transform.width > 0,
              transform.height.isFinite, transform.height > 0 else {
            return TextStyle().fontScale
        }
        let size = sizeAt(frame: frame)
        let widthRatio = size.width / transform.width
        let heightRatio = size.height / transform.height
        guard widthRatio.isFinite, widthRatio > 0,
              heightRatio.isFinite, heightRatio > 0 else {
            return baseScale
        }
        return baseScale * min(widthRatio, heightRatio)
    }

    public func textStyleAt(frame: Int) -> TextStyle {
        var style = textStyle ?? TextStyle()
        style.fontScale = textScaleAt(frame: frame)
        return style
    }

    /// Resolve the full Transform at `frame`
    public func transformAt(frame: Int) -> Transform {
        let tl = topLeftAt(frame: frame)
        let sz = sizeAt(frame: frame)
        var t = transform
        t.centerX = tl.x + sz.width / 2
        t.centerY = tl.y + sz.height / 2
        t.width = sz.width
        t.height = sz.height
        t.rotation = rotationAt(frame: frame)
        return t
    }

    public var hasTransformAnimation: Bool {
        (positionTrack?.isActive ?? false)
            || (scaleTrack?.isActive ?? false)
            || (rotationTrack?.isActive ?? false)
    }

    public func cropAt(frame: Int) -> Crop {
        cropTrack?.sample(at: keyframeOffset(forFrame: frame), fallback: crop) ?? crop
    }

    public func liveVolumeKfDb(at frame: Int) -> Double? {
        guard contains(timelineFrame: frame),
              let track = volumeTrack, track.isActive else { return nil }
        return track.sample(at: frame - startFrame, fallback: 0)
    }

    /// Effective linear volume at `frame`: keyframe envelope first, fade ramp on top, static volume as outer gain.
    public func volumeAt(frame: Int) -> Double {
        let kfGain: Double
        if let track = volumeTrack, track.isActive {
            let dB = track.sample(at: keyframeOffset(forFrame: frame), fallback: 0)
            kfGain = VolumeScale.linearFromDb(dB)
        } else {
            kfGain = 1.0
        }
        return volume * kfGain * fadeMultiplier(at: frame)
    }

    public var hasDenoiseEnabled: Bool {
        effects?.contains { $0.type == Clip.denoiseEffectType && $0.enabled } ?? false
    }

    public var denoiseAmount: Double {
        effects?.first { $0.type == Clip.denoiseEffectType }?.params["amount"]?.value ?? Clip.defaultDenoiseAmount
    }

    public static let denoiseEffectType = "audio.denoise"
    public static let defaultDenoiseAmount: Double = 0.6

    public func rawVolumeAt(frame: Int) -> Double {
        let kfGain: Double
        if let track = volumeTrack, track.isActive {
            kfGain = VolumeScale.linearFromDb(track.sample(at: keyframeOffset(forFrame: frame), fallback: 0))
        } else {
            kfGain = 1.0
        }
        return volume * kfGain
    }

    /// 0…1 envelope from the fade head/tail ramps.
    public func fadeMultiplier(at frame: Int) -> Double {
        let rel = frame - startFrame
        guard rel >= 0, rel <= durationFrames else { return 0 }
        let inMul: Double = {
            guard fadeInFrames > 0 else { return 1.0 }
            let t = min(1.0, Double(rel) / Double(fadeInFrames))
            return fadeInInterpolation == .smooth ? smoothstep(t) : t
        }()
        let outRem = durationFrames - rel
        let outMul: Double = {
            guard fadeOutFrames > 0 else { return 1.0 }
            let t = min(1.0, Double(outRem) / Double(fadeOutFrames))
            return fadeOutInterpolation == .smooth ? smoothstep(t) : t
        }()
        return min(inMul, outMul)
    }

    /// Project-timeline-frame → source-seconds through this clip's placement, trim, and speed; nil outside the clip.
    public func sourceSeconds(atTimelineFrame frame: Int, fps: Int) -> Double? {
        guard fps > 0, contains(timelineFrame: frame) else { return nil }
        let played = sourceFramesPlayed(atTimelineOffset: Double(frame - startFrame))
        return (Double(trimStartFrame) + played) / Double(fps)
    }

    /// Source-seconds → project-timeline-frame through this clip's placement, trim, and speed.
    public func timelineFrame(sourceSeconds t: Double, fps: Int) -> Int? {
        let sourceFrame = t * Double(fps)
        let offsetFromTrim = sourceFrame - Double(trimStartFrame)
        guard offsetFromTrim >= 0 else { return nil }
        let offset = speedCurve == nil
            ? offsetFromTrim / max(speed, 0.0001)
            : timelineOffset(atSourceFramesPlayed: offsetFromTrim)
        let frame = Int((Double(startFrame) + offset).rounded())
        guard frame >= startFrame && frame < endFrame else { return nil }
        return frame
    }
}

public enum FadeEdge { case left, right }

extension Clip {
    /// Fresh clip id; link/caption group ids remapped consistently via `groups`.
    public mutating func freshenIds(groups: inout [String: String]) {
        func remap(_ old: String?) -> String? {
            guard let old else { return nil }
            if let new = groups[old] { return new }
            let new = UUID().uuidString
            groups[old] = new
            return new
        }
        id = UUID().uuidString
        linkGroupId = remap(linkGroupId)
        captionGroupId = remap(captionGroupId)
    }

    /// Normalizes the boundary keyframe and drops keyframes beyond the clip.
    public mutating func clampKeyframesToDuration() {
        opacityTrack = clampedKeyframeTrack(opacityTrack)
        positionTrack = clampedKeyframeTrack(positionTrack)
        scaleTrack = clampedKeyframeTrack(scaleTrack)
        rotationTrack = clampedKeyframeTrack(rotationTrack)
        cropTrack = clampedKeyframeTrack(cropTrack)
        volumeTrack = clampedKeyframeTrack(volumeTrack)
        setBlurKeyframeTrack(clampedKeyframeTrack(blurKeyframeTrack))
    }

    public mutating func rescaleKeyframes(by scale: Double) {
        opacityTrack = rescaledKeyframeTrack(opacityTrack, by: scale)
        positionTrack = rescaledKeyframeTrack(positionTrack, by: scale)
        scaleTrack = rescaledKeyframeTrack(scaleTrack, by: scale)
        rotationTrack = rescaledKeyframeTrack(rotationTrack, by: scale)
        cropTrack = rescaledKeyframeTrack(cropTrack, by: scale)
        volumeTrack = rescaledKeyframeTrack(volumeTrack, by: scale)
        setBlurKeyframeTrack(rescaledKeyframeTrack(blurKeyframeTrack, by: scale))
    }

    private func clampedKeyframeTrack<V: Codable & Sendable & Equatable>(
        _ track: KeyframeTrack<V>?
    ) -> KeyframeTrack<V>? {
        guard var track else { return nil }
        var normalized = KeyframeTrack<V>()
        for kf in track.keyframes where kf.frame >= 0 && kf.frame <= durationFrames {
            var next = kf
            next.frame = min(next.frame, max(0, durationFrames - 1))
            normalized.upsert(next)
        }
        track.keyframes = normalized.keyframes
        return track.keyframes.isEmpty ? nil : track
    }

    private func rescaledKeyframeTrack<V: Codable & Sendable & Equatable>(
        _ track: KeyframeTrack<V>?,
        by scale: Double
    ) -> KeyframeTrack<V>? {
        guard let existing = track else { return nil }
        guard scale.isFinite, scale > 0 else { return existing }
        var normalized = KeyframeTrack<V>()
        for kf in existing.keyframes {
            var next = kf
            next.frame = min(
                max(0, durationFrames - 1),
                Int((Double(kf.frame) * scale).rounded())
            )
            normalized.upsert(next)
        }
        return normalized.keyframes.isEmpty ? nil : normalized
    }

    /// Clamp fade ramps so head + tail can't exceed the clip's duration.
    public mutating func clampFadesToDuration() {
        fadeInFrames = max(0, min(fadeInFrames, durationFrames))
        fadeOutFrames = max(0, min(fadeOutFrames, durationFrames - fadeInFrames))
    }

    public mutating func rescaleWordTimings(from oldDuration: Int) {
        guard mediaType == .text, let timings = wordTimings, oldDuration > 0, durationFrames > 0 else { return }
        let scale = Double(durationFrames) / Double(oldDuration)
        wordTimings = timings.map { timing in
            let start = min(max(0, Int((Double(timing.startFrame) * scale).rounded())), max(0, durationFrames - 1))
            let end = min(max(start + 1, Int((Double(timing.endFrame) * scale).rounded())), durationFrames)
            return WordTiming(text: timing.text, startFrame: start, endFrame: end)
        }
    }

    /// Set the fade length for one edge and clamp to fit.
    public mutating func setFade(_ edge: FadeEdge, frames: Int) {
        let v = max(0, frames)
        switch edge {
        case .left:  fadeInFrames  = v
        case .right: fadeOutFrames = v
        }
        clampFadesToDuration()
    }

    public mutating func setFadeInterpolation(_ edge: FadeEdge, _ interpolation: Interpolation) {
        switch edge {
        case .left:  fadeInInterpolation  = interpolation
        case .right: fadeOutInterpolation = interpolation
        }
    }

    public func fadeFrames(_ edge: FadeEdge) -> Int {
        edge == .left ? fadeInFrames : fadeOutFrames
    }

    public func fadeInterpolation(_ edge: FadeEdge) -> Interpolation {
        edge == .left ? fadeInInterpolation : fadeOutInterpolation
    }

    public mutating func setDuration(_ newDuration: Int) {
        let oldDuration = durationFrames
        durationFrames = newDuration
        rescaleWordTimings(from: oldDuration)
        clampKeyframesToDuration()
        clampFadesToDuration()
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func normalizedValue(forKey key: CodingKeys) -> Double {
            let value = (try? c.decode(Double.self, forKey: key)) ?? 0
            return (0...1).contains(value) ? value : 0
        }
        self.init(
            id: (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString,
            mediaRef: try c.decode(String.self, forKey: .mediaRef),
            mediaType: (try? c.decode(ClipType.self, forKey: .mediaType)) ?? .video,
            sourceClipType: (try? c.decode(ClipType.self, forKey: .sourceClipType)) ?? .video,
            startFrame: try c.decode(Int.self, forKey: .startFrame),
            durationFrames: try c.decode(Int.self, forKey: .durationFrames),
            trimStartFrame: (try? c.decode(Int.self, forKey: .trimStartFrame)) ?? 0,
            trimEndFrame: (try? c.decode(Int.self, forKey: .trimEndFrame)) ?? 0,
            speed: (try? c.decode(Double.self, forKey: .speed)) ?? 1.0,
            volume: (try? c.decode(Double.self, forKey: .volume)) ?? 1.0,
            fadeInFrames: (try? c.decode(Int.self, forKey: .fadeInFrames)) ?? 0,
            fadeOutFrames: (try? c.decode(Int.self, forKey: .fadeOutFrames)) ?? 0,
            fadeInInterpolation: (try? c.decode(Interpolation.self, forKey: .fadeInInterpolation)) ?? .linear,
            fadeOutInterpolation: (try? c.decode(Interpolation.self, forKey: .fadeOutInterpolation)) ?? .linear,
            opacity: (try? c.decode(Double.self, forKey: .opacity)) ?? 1.0,
            transform: (try? c.decode(Transform.self, forKey: .transform)) ?? Transform(),
            crop: (try? c.decode(Crop.self, forKey: .crop)) ?? Crop(),
            edgeRounding: normalizedValue(forKey: .edgeRounding),
            edgeSoftness: normalizedValue(forKey: .edgeSoftness),
            linkGroupId: try? c.decode(String.self, forKey: .linkGroupId),
            captionGroupId: try? c.decode(String.self, forKey: .captionGroupId),
            multicamGroupId: try? c.decode(String.self, forKey: .multicamGroupId),
            textContent: try? c.decode(String.self, forKey: .textContent),
            textStyle: try? c.decode(TextStyle.self, forKey: .textStyle),
            textAnimation: try? c.decode(TextAnimation.self, forKey: .textAnimation),
            wordTimings: try? c.decode([WordTiming].self, forKey: .wordTimings),
            wordStyles: try? c.decode([Int: WordStyle].self, forKey: .wordStyles),
            textFillMode: try? c.decode(TextFillMode.self, forKey: .textFillMode),
            shape: try? c.decode(ClipShape.self, forKey: .shape),
            opacityTrack: try? c.decode(KeyframeTrack<Double>.self, forKey: .opacityTrack),
            positionTrack: try? c.decode(KeyframeTrack<AnimPair>.self, forKey: .positionTrack),
            scaleTrack: try? c.decode(KeyframeTrack<AnimPair>.self, forKey: .scaleTrack),
            rotationTrack: try? c.decode(KeyframeTrack<Double>.self, forKey: .rotationTrack),
            cropTrack: try? c.decode(KeyframeTrack<Crop>.self, forKey: .cropTrack),
            volumeTrack: try? c.decode(KeyframeTrack<Double>.self, forKey: .volumeTrack),
            effects: try? c.decode([Effect].self, forKey: .effects),
            blendMode: try? c.decode(BlendMode.self, forKey: .blendMode),
            masks: try? c.decode([ClipMask].self, forKey: .masks),
            speedCurve: try? c.decode(SpeedCurve.self, forKey: .speedCurve),
            templatePage: try? c.decode(String.self, forKey: .templatePage)
        )
    }
}

public struct Transform: Codable, Sendable, Equatable, Hashable {
    public static let tiltRotationRange = -89.0...89.0

    public var centerX: Double = 0.5
    public var centerY: Double = 0.5
    public var width: Double = 1
    public var height: Double = 1
    public var rotation: Double = 0 // degrees, positive = clockwise
    public var rotationX: Double = 0
    public var rotationY: Double = 0
    public var flipHorizontal: Bool = false
    public var flipVertical: Bool = false

    public var hasTiltRotation: Bool { rotationX != 0 || rotationY != 0 }

    public var topLeft: (x: Double, y: Double) {
        (centerX - width / 2, centerY - height / 2)
    }

    public var center: (x: Double, y: Double) {
        (centerX, centerY)
    }

    public init(
        centerX: Double = 0.5,
        centerY: Double = 0.5,
        width: Double = 1,
        height: Double = 1,
        rotation: Double = 0,
        rotationX: Double = 0,
        rotationY: Double = 0,
        flipHorizontal: Bool = false,
        flipVertical: Bool = false
    ) {
        self.centerX = centerX
        self.centerY = centerY
        self.width = width
        self.height = height
        self.rotation = rotation
        self.rotationX = rotationX
        self.rotationY = rotationY
        self.flipHorizontal = flipHorizontal
        self.flipVertical = flipVertical
    }

    public init(topLeft tl: (x: Double, y: Double), width w: Double, height h: Double) {
        self.centerX = tl.x + w / 2
        self.centerY = tl.y + h / 2
        self.width = w
        self.height = h
    }

    public init(center c: (x: Double, y: Double), width w: Double, height h: Double) {
        self.centerX = c.x
        self.centerY = c.y
        self.width = w
        self.height = h
    }

    private enum CodingKeys: String, CodingKey {
        case centerX, centerY, width, height, rotation, rotationX, rotationY
        case flipHorizontal, flipVertical
        // Legacy keys
        case x, y
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let w = try c.decodeIfPresent(Double.self, forKey: .width) ?? 1
        let h = try c.decodeIfPresent(Double.self, forKey: .height) ?? 1
        if let cx = try c.decodeIfPresent(Double.self, forKey: .centerX) {
            self.centerX = cx
        } else if let oldX = try c.decodeIfPresent(Double.self, forKey: .x) {
            self.centerX = oldX + w - 0.5
        } else {
            self.centerX = 0.5
        }
        if let cy = try c.decodeIfPresent(Double.self, forKey: .centerY) {
            self.centerY = cy
        } else if let oldY = try c.decodeIfPresent(Double.self, forKey: .y) {
            self.centerY = oldY + h - 0.5
        } else {
            self.centerY = 0.5
        }
        self.width = w
        self.height = h
        self.rotation = try c.decodeIfPresent(Double.self, forKey: .rotation) ?? 0
        self.rotationX = try c.decodeIfPresent(Double.self, forKey: .rotationX) ?? 0
        self.rotationY = try c.decodeIfPresent(Double.self, forKey: .rotationY) ?? 0
        self.flipHorizontal = try c.decodeIfPresent(Bool.self, forKey: .flipHorizontal) ?? false
        self.flipVertical = try c.decodeIfPresent(Bool.self, forKey: .flipVertical) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(centerX, forKey: .centerX)
        try c.encode(centerY, forKey: .centerY)
        try c.encode(width, forKey: .width)
        try c.encode(height, forKey: .height)
        try c.encode(rotation, forKey: .rotation)
        try c.encode(rotationX, forKey: .rotationX)
        try c.encode(rotationY, forKey: .rotationY)
        try c.encode(flipHorizontal, forKey: .flipHorizontal)
        try c.encode(flipVertical, forKey: .flipVertical)
    }

    /// Snap a value to canvas boundaries (0 or 1) within threshold.
    public static func snapToBoundary(_ value: Double, threshold: Double) -> Double {
        if abs(value) < threshold { return 0 }
        if abs(value - 1) < threshold { return 1 }
        return value
    }

    /// Snap clip edges to canvas boundaries (0 or 1).
    public mutating func snapToCanvasEdges(threshold: Double) {
        let tl = topLeft
        let snappedLeft = Self.snapToBoundary(tl.x, threshold: threshold)
        let snappedRight = Self.snapToBoundary(tl.x + width, threshold: threshold)
        if snappedLeft != tl.x {
            centerX -= (tl.x - snappedLeft)
        } else if snappedRight != tl.x + width {
            centerX -= (tl.x + width - snappedRight)
        }

        let tl2 = topLeft
        let snappedTop = Self.snapToBoundary(tl2.y, threshold: threshold)
        let snappedBottom = Self.snapToBoundary(tl2.y + height, threshold: threshold)
        if snappedTop != tl2.y {
            centerY -= (tl2.y - snappedTop)
        } else if snappedBottom != tl2.y + height {
            centerY -= (tl2.y + height - snappedBottom)
        }
    }

    /// Snap per-axis within threshold. Return tuple lets callers draw guide indicators.
    @discardableResult
    public mutating func snapCenterToCanvasCenter(thresholdH: Double, thresholdV: Double) -> (x: Bool, y: Bool) {
        var snappedX = false
        var snappedY = false
        if abs(centerX - 0.5) < thresholdH {
            centerX = 0.5
            snappedX = true
        }
        if abs(centerY - 0.5) < thresholdV {
            centerY = 0.5
            snappedY = true
        }
        return (snappedX, snappedY)
    }
}

/// Per-clip crop as edge insets in normalized (0–1) source coordinates.
public struct Crop: Codable, Sendable, Equatable {
    public static let minimumVisibleFraction = 0.05

    public var left: Double = 0
    public var top: Double = 0
    public var right: Double = 0
    public var bottom: Double = 0

    public init(left: Double = 0, top: Double = 0, right: Double = 0, bottom: Double = 0) {
        self.left = left
        self.top = top
        self.right = right
        self.bottom = bottom
    }

    public var isIdentity: Bool { left == 0 && top == 0 && right == 0 && bottom == 0 }
    public var visibleWidthFraction: Double { max(0, 1 - left - right) }
    public var visibleHeightFraction: Double { max(0, 1 - top - bottom) }

    public mutating func setInset(_ value: Double, edge: Edge) {
        guard value.isFinite else { return }
        let inset = min(max(0, value), maximumInset(for: edge))
        switch edge {
        case .left: left = inset
        case .top: top = inset
        case .right: right = inset
        case .bottom: bottom = inset
        }
    }

    public func inset(for edge: Edge) -> Double {
        switch edge {
        case .left: left
        case .top: top
        case .right: right
        case .bottom: bottom
        }
    }

    public func maximumInset(for edge: Edge) -> Double {
        let maximum = switch edge {
        case .left: 1 - Self.minimumVisibleFraction - right
        case .top: 1 - Self.minimumVisibleFraction - bottom
        case .right: 1 - Self.minimumVisibleFraction - left
        case .bottom: 1 - Self.minimumVisibleFraction - top
        }
        return min(1, max(0, maximum))
    }

    public enum Edge: Sendable {
        case left, top, right, bottom
    }
}

public struct CropAspectRatio: Hashable, Sendable {
    public let horizontal: Double
    public let vertical: Double

    public init?(horizontal: Double, vertical: Double) {
        guard horizontal.isFinite, vertical.isFinite,
              horizontal > 0, vertical > 0,
              (horizontal / vertical).isFinite else { return nil }
        self.horizontal = horizontal
        self.vertical = vertical
    }

    public init?(pixelWidth: Int, pixelHeight: Int) {
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }
        var a = pixelWidth
        var b = pixelHeight
        while b != 0 { (a, b) = (b, a % b) }
        self.init(horizontal: Double(pixelWidth / a), vertical: Double(pixelHeight / a))
    }

    public init?(pixelAspect: Double) {
        guard pixelAspect.isFinite, pixelAspect > 0 else { return nil }
        self.init(horizontal: max(pixelAspect, 1), vertical: max(1 / pixelAspect, 1))
    }

    public var pixelAspect: Double { horizontal / vertical }
    public var horizontalText: String { Self.format(horizontal) }
    public var verticalText: String { Self.format(vertical) }
    public var label: String { "\(horizontalText):\(verticalText)" }

    private static func format(_ value: Double) -> String {
        String(format: "%.6g", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    public static func preset(_ horizontal: Double, _ vertical: Double) -> CropAspectRatio {
        CropAspectRatio(validatedHorizontal: horizontal, vertical: vertical)
    }

    private init(validatedHorizontal: Double, vertical: Double) {
        self.horizontal = validatedHorizontal
        self.vertical = vertical
    }
}

public enum CropAspectLock: Hashable, Sendable {
    case free, original, fixed(CropAspectRatio)

    public static let r16x9 = fixed(CropAspectRatio.preset(16, 9))
    public static let r9x16 = fixed(CropAspectRatio.preset(9, 16))
    public static let r1x1 = fixed(CropAspectRatio.preset(1, 1))
    public static let r4x3 = fixed(CropAspectRatio.preset(4, 3))
    public static let r3x4 = fixed(CropAspectRatio.preset(3, 4))
    public static let r21x9 = fixed(CropAspectRatio.preset(21, 9))
    public static let presets = [free, original, r16x9, r9x16, r1x1, r4x3, r3x4, r21x9]

    public var label: String {
        switch self {
        case .free: "Freeform"
        case .original: "Original"
        case let .fixed(ratio): ratio.label
        }
    }

    public var aspectRatio: CropAspectRatio? {
        guard case let .fixed(ratio) = self else { return nil }
        return ratio
    }

    public var pixelAspect: Double? { aspectRatio?.pixelAspect }

    public static func locked(to ratio: CropAspectRatio) -> CropAspectLock {
        presets.first {
            guard let preset = $0.pixelAspect else { return false }
            return abs(preset - ratio.pixelAspect) < 1e-9
        } ?? .fixed(ratio)
    }
}

extension Timeline {
    /// Visual clips on screen at `frame`, top track first.
    public func visualClips(at frame: Int) -> [Clip] {
        tracks
            .filter { $0.type == .video && !$0.hidden }
            .flatMap { $0.clips.filter { $0.contains(timelineFrame: frame) } }
    }
}

extension Timeline {
    /// "V1", "A1", "I1" for the track at `trackIndex`: visual tracks count up from the audio boundary, audio tracks count down.
    public func trackDesignation(at trackIndex: Int) -> String {
        guard tracks.indices.contains(trackIndex) else { return "" }
        let type = tracks[trackIndex].type
        let firstAudioIndex = tracks.firstIndex { $0.type == .audio } ?? tracks.count
        let range = type == .audio ? 0..<(trackIndex + 1) : trackIndex..<max(trackIndex + 1, firstAudioIndex)
        let n = range.filter { tracks[$0].type == type }.count
        return "\(type.trackLabelPrefix)\(n)"
    }
}
