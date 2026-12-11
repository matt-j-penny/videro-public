import Foundation

/// A shape clip to place on the timeline.
public struct ShapeClipSpec: Sendable, Equatable {
    public var trackIndex: Int
    public let startFrame: Int
    public let durationFrames: Int
    public let shape: ClipShape
    public let transform: Transform
    public let opacity: Double

    public init(
        trackIndex: Int,
        startFrame: Int,
        durationFrames: Int,
        shape: ClipShape,
        transform: Transform,
        opacity: Double = 1
    ) {
        self.trackIndex = trackIndex
        self.startFrame = startFrame
        self.durationFrames = durationFrames
        self.shape = shape
        self.transform = transform
        self.opacity = opacity
    }

    var frames: Range<Int> { startFrame..<(startFrame + durationFrames) }
}

extension Timeline {
    /// Adds a shape clip per spec on an existing track, overwriting what each covers; returns ids in spec order.
    @discardableResult
    public mutating func placeShapeClips(_ specs: [ShapeClipSpec]) -> [String] {
        var ids: [String] = []
        for spec in specs where tracks.indices.contains(spec.trackIndex) {
            let start = max(0, spec.startFrame)
            let duration = max(1, spec.durationFrames)
            clearRegion(trackIndex: spec.trackIndex, start: start, end: start + duration, pruning: false)
            let clip = Clip(
                mediaRef: "",
                mediaType: .shape,
                sourceClipType: .shape,
                startFrame: start,
                durationFrames: duration,
                opacity: spec.opacity,
                transform: spec.transform,
                shape: spec.shape
            )
            tracks[spec.trackIndex].clips.append(clip)
            ids.append(clip.id)
        }
        for index in Set(specs.map(\.trackIndex)) where tracks.indices.contains(index) {
            tracks[index].clips.sort { $0.startFrame < $1.startFrame }
        }
        return ids
    }

    /// Stacks specs on new top tracks so later specs paint over earlier ones they share frames with.
    @discardableResult
    public mutating func placeShapeClipsOnNewTracks(_ specs: [ShapeClipSpec]) -> [String] {
        let lanes = ShapeClipSpec.paintOrderLanes(specs.map(\.frames))
        let laneCount = (lanes.max() ?? -1) + 1
        guard laneCount > 0 else { return [] }
        var topIndex = 0
        for _ in 0..<laneCount { topIndex = insertTrack(Track(type: .video), at: 0) }
        var placed = specs
        for index in placed.indices {
            placed[index].trackIndex = topIndex + laneCount - 1 - lanes[index]
        }
        return placeShapeClips(placed)
    }
}

extension ShapeClipSpec {
    /// Lane per range, 0 at the bottom: each range sits above every earlier range it overlaps.
    static func paintOrderLanes(_ ranges: [Range<Int>]) -> [Int] {
        var lanes: [Int] = []
        lanes.reserveCapacity(ranges.count)
        for (index, range) in ranges.enumerated() {
            let below = ranges[..<index].indices.filter { ranges[$0].overlaps(range) }.map { lanes[$0] }.max()
            lanes.append(below.map { $0 + 1 } ?? 0)
        }
        return lanes
    }
}
