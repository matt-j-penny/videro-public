import CoreMedia

/// The fixed frame grid a screen recording is written on, so a still screen repeats its frame and the file stays constant-rate.
struct ScreenFrameClock {
    let origin: CMTime
    let framesPerSecond: Int32

    /// The slot a newly captured frame belongs in.
    func nearestIndex(at time: CMTime) -> Int64 {
        index(at: time, rounding: .roundHalfAwayFromZero)
    }

    /// The last slot that has started by `time`.
    func lastIndex(through time: CMTime) -> Int64 {
        index(at: time, rounding: .roundTowardNegativeInfinity)
    }

    func time(at index: Int64) -> CMTime {
        origin + CMTime(value: index, timescale: framesPerSecond)
    }

    private func index(at time: CMTime, rounding: CMTimeRoundingMethod) -> Int64 {
        CMTimeConvertScale(time - origin, timescale: framesPerSecond, method: rounding).value
    }
}
