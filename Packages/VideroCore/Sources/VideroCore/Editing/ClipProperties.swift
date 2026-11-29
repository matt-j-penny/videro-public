import Foundation

extension Clip {
    public static let opacityRange: ClosedRange<Double> = 0...1
    /// Top-left position in canvas fractions; generous so clips can sit fully off-canvas.
    public static let positionRange: ClosedRange<Double> = -10...10
    public static let volumeDbRange: ClosedRange<Double> = VolumeScale.floorDb...VolumeScale.ceilingDb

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
}
