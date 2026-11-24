import CoreMedia

/// Maps capture-clock times to recording times by cutting out paused intervals.
struct RecordingPauseTimeline {
    private var pauses: [(start: CMTime, end: CMTime?)] = []

    var isPaused: Bool { pauses.last.map { $0.end == nil } ?? false }

    mutating func pause(at time: CMTime) {
        guard !isPaused, time.isValid else { return }
        pauses.append((time, nil))
    }

    mutating func resume(at time: CMTime) {
        guard isPaused, time.isValid, let start = pauses.last?.start else { return }
        pauses[pauses.count - 1].end = max(start, time)
    }

    /// The time with earlier pauses removed, or `nil` when it falls inside a pause. Pauses before `origin` don't count.
    func adjusted(_ time: CMTime, origin: CMTime) -> CMTime? {
        let resolved = resolve(time, origin: origin)
        return resolved.isPaused ? nil : resolved.time
    }

    /// Like `adjusted`, but a time inside a pause maps to the moment that pause began.
    func adjustedClamped(_ time: CMTime, origin: CMTime) -> CMTime {
        resolve(time, origin: origin).time
    }

    private func resolve(_ time: CMTime, origin: CMTime) -> (time: CMTime, isPaused: Bool) {
        var removed = CMTime.zero
        for pause in pauses {
            let start = max(pause.start, origin)
            guard time >= start else { break }
            guard let end = pause.end, end <= time else { return (start - removed, true) }
            if end > start { removed = removed + (end - start) }
        }
        return (time - removed, false)
    }
}

extension CMSampleBuffer {
    /// A copy presented at `time`, keeping the per-sample duration.
    func retimed(to time: CMTime) -> CMSampleBuffer? {
        var timing = CMSampleTimingInfo()
        guard CMSampleBufferGetSampleTimingInfo(self, at: 0, timingInfoOut: &timing) == noErr else { return nil }
        timing.presentationTimeStamp = time
        timing.decodeTimeStamp = .invalid
        var copy: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: self,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleBufferOut: &copy
        )
        return copy
    }
}
