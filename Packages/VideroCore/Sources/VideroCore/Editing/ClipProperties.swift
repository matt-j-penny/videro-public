import Foundation

extension Clip {
    public static let opacityRange: ClosedRange<Double> = 0...1
    /// Top-left position in canvas fractions; generous so clips can sit fully off-canvas.
    public static let positionRange: ClosedRange<Double> = -10...10
    public static let volumeDbRange: ClosedRange<Double> = VolumeScale.floorDb...VolumeScale.ceilingDb
    public static let rotationRange: ClosedRange<Double> = -3600...3600
    /// Width in canvas widths.
    public static let scaleRange: ClosedRange<Double> = 0.01...100

    /// Volume the inspector shows at `frame`: the keyframed level when animated, otherwise the static gain.
    public func inspectorVolumeDb(at frame: Int) -> Double {
        liveVolumeKfDb(at: frame) ?? VolumeScale.dbFromLinear(volume)
    }

    /// Sets opacity at `frame`: a keyframe when opacity is animated, otherwise the static value.
    public mutating func setOpacity(_ value: Double, at frame: Int) {
        if opacityTrack?.isActive == true {
            guard contains(timelineFrame: frame) else { return }
            upsertKeyframe(in: \.opacityTrack, frame: frame, value: value)
        } else {
            opacity = value
        }
    }

    /// Sets volume at `frame`: a keyframe when volume is animated, otherwise the static gain.
    public mutating func setVolume(db: Double, at frame: Int) {
        if volumeTrack?.isActive == true {
            guard contains(timelineFrame: frame) else { return }
            upsertKeyframe(in: \.volumeTrack, frame: frame, value: db)
        } else {
            volume = VolumeScale.linearFromDb(db)
        }
    }

    /// Moves the top-left corner at `frame`; a nil axis keeps its current value.
    public mutating func setPosition(x: Double?, y: Double?, at frame: Int) {
        let topLeft = topLeftAt(frame: frame)
        let newX = x ?? topLeft.x
        let newY = y ?? topLeft.y
        if positionTrack?.isActive == true {
            guard contains(timelineFrame: frame) else { return }
            upsertKeyframe(in: \.positionTrack, frame: frame, value: AnimPair(a: newX, b: newY))
        } else {
            let size = sizeAt(frame: frame)
            transform.centerX = newX + size.width / 2
            transform.centerY = newY + size.height / 2
        }
    }

    /// Sets rotation in degrees at `frame`: a keyframe when rotation is animated, otherwise the static value.
    public mutating func setRotation(_ degrees: Double, at frame: Int) {
        if rotationTrack?.isActive == true {
            guard contains(timelineFrame: frame) else { return }
            upsertKeyframe(in: \.rotationTrack, frame: frame, value: degrees)
        } else {
            transform.rotation = degrees
        }
    }

    /// Sets a visual clip's width in canvas widths, keeping its source aspect; `canvasAspect` is source aspect over canvas aspect.
    public mutating func setScale(_ width: Double, at frame: Int, canvasAspect: Double) {
        guard width.isFinite, width > 0, mediaType != .text else { return }
        let height = width / canvasAspect
        if scaleTrack?.isActive == true {
            guard contains(timelineFrame: frame) else { return }
            upsertKeyframe(in: \.scaleTrack, frame: frame, value: AnimPair(a: width, b: height))
        } else {
            transform.width = width
            transform.height = height
        }
    }

    public mutating func resetVolume() {
        volume = 1
        volumeTrack = nil
    }

    public mutating func resetOpacity() {
        opacity = 1
        opacityTrack = nil
    }

    public mutating func resetPosition() {
        transform.centerX = Transform().centerX
        transform.centerY = Transform().centerY
        positionTrack = nil
    }

    public mutating func resetRotation() {
        transform.rotation = Transform().rotation
        rotationTrack = nil
    }

    public mutating func resetTilt() {
        transform.rotationX = 0
        transform.rotationY = 0
    }

    /// Adds a keyframe holding the property's current value at `frame`; outside the clip nothing changes.
    public mutating func stampKeyframe(for property: AnimatableProperty, at frame: Int) {
        guard contains(timelineFrame: frame) else { return }
        switch property {
        case .opacity:
            upsertKeyframe(in: \.opacityTrack, frame: frame, value: rawOpacityAt(frame: frame))
        case .position:
            let topLeft = topLeftAt(frame: frame)
            upsertKeyframe(in: \.positionTrack, frame: frame, value: AnimPair(a: topLeft.x, b: topLeft.y))
        case .scale:
            let size = sizeAt(frame: frame)
            upsertKeyframe(in: \.scaleTrack, frame: frame, value: AnimPair(a: size.width, b: size.height))
        case .rotation:
            upsertKeyframe(in: \.rotationTrack, frame: frame, value: rotationAt(frame: frame))
        case .crop:
            upsertKeyframe(in: \.cropTrack, frame: frame, value: cropAt(frame: frame))
        case .blur:
            upsertBlurKeyframe(frame: frame, value: blurRadius(at: frame))
        case .volume:
            upsertKeyframe(in: \.volumeTrack, frame: frame, value: volumeTrack?.sample(at: frame - startFrame, fallback: 0) ?? 0)
        }
    }

    /// The longest fade the inspector offers, in seconds: one clip's length, or a minute across several.
    public static func fadeLimitSeconds(of clips: [Clip], fps: Int) -> Double {
        clips.count == 1 ? Double(clips[0].durationFrames) / Double(max(1, fps)) : 60
    }

    /// A fade length in seconds as whole frames at `fps`.
    public static func fadeFrames(seconds: Double, fps: Int) -> Int {
        Int((seconds * Double(max(1, fps))).rounded())
    }

    public func fadeSeconds(_ edge: FadeEdge, fps: Int) -> Double {
        Double(fadeFrames(edge)) / Double(max(1, fps))
    }
}
