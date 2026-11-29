import Foundation

public struct SilenceRemovalSettings: Equatable, Sendable {
    public static let minimumPauseRange = 0.25...3.0
    public static let speechPaddingRange = 0.0...0.5

    public static let `default` = SilenceRemovalSettings(
        uncheckedMinimumPauseSeconds: 0.5,
        uncheckedSpeechPaddingSeconds: 0.15
    )

    public let minimumPauseSeconds: Double
    public let speechPaddingSeconds: Double

    public init?(minimumPauseSeconds: Double, speechPaddingSeconds: Double) {
        guard minimumPauseSeconds.isFinite,
              speechPaddingSeconds.isFinite,
              Self.minimumPauseRange.contains(minimumPauseSeconds),
              Self.speechPaddingRange.contains(speechPaddingSeconds) else { return nil }
        self.init(
            uncheckedMinimumPauseSeconds: minimumPauseSeconds,
            uncheckedSpeechPaddingSeconds: speechPaddingSeconds
        )
    }

    private init(uncheckedMinimumPauseSeconds: Double, uncheckedSpeechPaddingSeconds: Double) {
        self.minimumPauseSeconds = uncheckedMinimumPauseSeconds
        self.speechPaddingSeconds = uncheckedSpeechPaddingSeconds
    }
}

public enum SilenceRemovalPlanner {
    public static func removableMask(
        from quietNonSpeechMask: [Bool],
        settings: SilenceRemovalSettings,
        cellDuration: Double = SpeechActivity.chunkDuration
    ) -> [Bool] {
        guard !quietNonSpeechMask.isEmpty, cellDuration.isFinite, cellDuration > 0 else { return [] }
        let minimumCells = cellCount(
            for: settings.minimumPauseSeconds,
            cellDuration: cellDuration,
            maximum: quietNonSpeechMask.count + 1
        )
        let paddingCells = cellCount(
            for: settings.speechPaddingSeconds,
            cellDuration: cellDuration,
            maximum: quietNonSpeechMask.count
        )
        var removable = [Bool](repeating: false, count: quietNonSpeechMask.count)
        var i = 0

        while i < quietNonSpeechMask.count {
            guard quietNonSpeechMask[i] else {
                i += 1
                continue
            }
            var j = i + 1
            while j < quietNonSpeechMask.count, quietNonSpeechMask[j] { j += 1 }
            if j - i >= minimumCells {
                let start = i + (i > 0 ? paddingCells : 0)
                let end = j - (j < quietNonSpeechMask.count ? paddingCells : 0)
                if start < end {
                    for cell in start..<end { removable[cell] = true }
                }
            }
            i = j
        }
        return removable
    }

    /// Clip-visible removable ranges in source-frame coordinates. These are the source of truth
    /// for both timeline shading and removal, including unpadded exposed clip edges.
    public static func visibleRemovableRanges(
        from removableMask: [Bool],
        visibleSourceRange: Range<Double>,
        framesPerSecond: Int,
        settings: SilenceRemovalSettings,
        cellDuration: Double = SpeechActivity.chunkDuration
    ) -> [Range<Double>] {
        let cellFrames = cellDuration * Double(max(1, framesPerSecond))
        guard cellFrames.isFinite, cellFrames > 0,
              visibleSourceRange.lowerBound.isFinite,
              visibleSourceRange.upperBound.isFinite else { return [] }
        let visibleCells = (visibleSourceRange.lowerBound / cellFrames)..<(visibleSourceRange.upperBound / cellFrames)
        return visibleRemovableCellRanges(
            from: removableMask,
            visibleRange: visibleCells,
            settings: settings,
            cellDuration: cellDuration
        ).map { ($0.lowerBound * cellFrames)..<($0.upperBound * cellFrames) }
    }

    private static func visibleRemovableCellRanges(
        from removableMask: [Bool],
        visibleRange: Range<Double>,
        settings: SilenceRemovalSettings,
        cellDuration: Double
    ) -> [Range<Double>] {
        guard !removableMask.isEmpty, !visibleRange.isEmpty,
              visibleRange.lowerBound.isFinite, visibleRange.upperBound.isFinite,
              cellDuration.isFinite, cellDuration > 0 else { return [] }
        let edgePadding = Double(cellCount(
            for: settings.speechPaddingSeconds,
            cellDuration: cellDuration,
            maximum: removableMask.count
        ))
        let scanStart = Int(max(
            0,
            min(Double(removableMask.count), (visibleRange.lowerBound - edgePadding).rounded(.down))
        ))
        let scanEnd = Int(max(
            Double(scanStart),
            min(Double(removableMask.count), (visibleRange.upperBound + edgePadding).rounded(.up))
        ))
        var ranges: [Range<Double>] = []
        var i = scanStart
        while i < scanEnd {
            guard removableMask[i] else { i += 1; continue }
            var j = i + 1
            while j < scanEnd, removableMask[j] { j += 1 }
            let sourceRange = Double(i)..<Double(j)
            let expanded = expandingToVisibleEdges(
                sourceRange,
                within: visibleRange,
                edgePadding: edgePadding
            )
            if expanded.overlaps(visibleRange) {
                let start = max(expanded.lowerBound, visibleRange.lowerBound)
                let end = min(expanded.upperBound, visibleRange.upperBound)
                if start < end { ranges.append(start..<end) }
            }
            i = j
        }
        return ranges
    }

    private static func expandingToVisibleEdges(
        _ removableRange: Range<Double>,
        within visibleRange: Range<Double>,
        edgePadding: Double
    ) -> Range<Double> {
        guard edgePadding >= 0 else { return removableRange }
        let start = removableRange.upperBound > visibleRange.lowerBound
            && removableRange.lowerBound <= visibleRange.lowerBound + edgePadding
            ? visibleRange.lowerBound
            : removableRange.lowerBound
        let end = removableRange.lowerBound < visibleRange.upperBound
            && removableRange.upperBound >= visibleRange.upperBound - edgePadding
            ? visibleRange.upperBound
            : removableRange.upperBound
        return start..<end
    }

    private static func cellCount(for seconds: Double, cellDuration: Double, maximum: Int) -> Int {
        let count = (seconds / cellDuration).rounded(.up)
        guard count.isFinite, count < Double(maximum) else { return maximum }
        return max(0, Int(count))
    }
}

/// Removable cells for a multicam mic: a cell is dead air only when every usable mic is quiet there.
public enum DeadAirMaskResolver {
    /// A clip's removable cells: its own media's, or the group's for a multicam mic.
    public static func removableMask(
        for clip: Clip,
        multicamGroups: [MulticamSource],
        settings: SilenceRemovalSettings,
        quietMaskForMedia: (String) throws -> [Bool]?
    ) rethrows -> [Bool]? {
        if let group = clip.multicamGroupId.flatMap({ id in multicamGroups.first { $0.id == id } }) {
            return try mask(for: clip, in: group, settings: settings, quietMaskForMedia: quietMaskForMedia)
        }
        return try quietMaskForMedia(clip.mediaRef).map { SilenceRemovalPlanner.removableMask(from: $0, settings: settings) }
    }

    public static func mask(
        for clip: Clip,
        in group: MulticamSource,
        settings: SilenceRemovalSettings,
        quietMaskForMedia: (String) throws -> [Bool]?
    ) rethrows -> [Bool]? {
        guard let member = group.member(mediaRef: clip.mediaRef),
              clip.mediaType == .audio else { return nil }

        let microphones = group.mics
        guard !microphones.isEmpty else { return nil }
        let cellSeconds = SpeechActivity.chunkDuration
        var alignedMasks: [(values: [Bool], offset: Int)] = []
        alignedMasks.reserveCapacity(microphones.count)
        for microphone in microphones {
            guard let values = try quietMaskForMedia(microphone.mediaRef),
                  !values.isEmpty else { return nil }
            let offset = Int((microphone.sync.offsetSeconds / cellSeconds).rounded())
            alignedMasks.append((values, offset))
        }

        let count = alignedMasks.reduce(0) { max($0, $1.values.count + $1.offset) }
        var groupMask = [Bool](repeating: true, count: count)
        for i in 0..<count {
            for mask in alignedMasks {
                let sourceIndex = i - mask.offset
                if mask.values.indices.contains(sourceIndex), !mask.values[sourceIndex] {
                    groupMask[i] = false
                    break
                }
            }
        }

        let shift = Int((member.sync.offsetSeconds / cellSeconds).rounded())
        let memberMask: [Bool]
        if shift > 0 {
            memberMask = Array(groupMask.dropFirst(shift))
        } else if shift < 0 {
            memberMask = [Bool](repeating: false, count: -shift) + groupMask
        } else {
            memberMask = groupMask
        }
        return SilenceRemovalPlanner.removableMask(from: memberMask, settings: settings)
    }
}
