import Foundation

/// A text clip to place on the timeline.
public struct TextClipSpec: Sendable, Equatable {
    public let trackIndex: Int
    public var startFrame: Int
    public var durationFrames: Int
    public let content: String
    public let style: TextStyle
    /// When nil the box is auto-fit to content and centered on the canvas.
    public let transform: Transform?
    public var captionGroupId: String?
    /// Per-word timing (clip-relative frames) for karaoke animation.
    public var words: [WordTiming]?
    public var animation: TextAnimation?
    public var fillMode: TextFillMode?

    public init(
        trackIndex: Int,
        startFrame: Int,
        durationFrames: Int,
        content: String,
        style: TextStyle,
        transform: Transform?,
        captionGroupId: String? = nil,
        words: [WordTiming]? = nil,
        animation: TextAnimation? = nil,
        fillMode: TextFillMode? = nil
    ) {
        self.trackIndex = trackIndex
        self.startFrame = startFrame
        self.durationFrames = durationFrames
        self.content = content
        self.style = style
        self.transform = transform
        self.captionGroupId = captionGroupId
        self.words = words
        self.animation = animation
        self.fillMode = fillMode
    }
}

extension Timeline {
    /// Adds a text clip per spec on an existing track and returns their ids in spec order; specs naming a missing track are skipped.
    /// `clearingRegions` overwrites what each spec covers; otherwise clips are added as given.
    @discardableResult
    public mutating func placeTextClips(_ specs: [TextClipSpec], clearingRegions: Bool, measure: TextMeasurer) rethrows -> [String] {
        var createdIds = [String?](repeating: nil, count: specs.count)
        let order = clearingRegions
            ? specs.indices.sorted { (specs[$0].trackIndex, specs[$0].startFrame, $0) < (specs[$1].trackIndex, specs[$1].startFrame, $1) }
            : Array(specs.indices)
        for i in order {
            let spec = specs[i]
            guard tracks.indices.contains(spec.trackIndex) else { continue }
            let start = max(0, spec.startFrame)
            let duration = max(1, spec.durationFrames)
            if clearingRegions {
                clearRegion(trackIndex: spec.trackIndex, start: start, end: start + duration, pruning: false)
            }
            let transform = try spec.transform ?? TextLayout.centeredTransform(
                content: spec.content, style: spec.style, canvasWidth: Double(width), canvasHeight: Double(height), measure: measure
            )
            var clip = Clip(
                mediaRef: "",
                mediaType: .text,
                sourceClipType: .text,
                startFrame: start,
                durationFrames: duration,
                transform: transform
            )
            clip.textContent = spec.content
            clip.textStyle = spec.style
            clip.captionGroupId = spec.captionGroupId
            clip.wordTimings = spec.words
            clip.textAnimation = spec.animation
            if let fillMode = spec.fillMode {
                clip.setTextFillMode(fillMode, footageMatteColor: spec.style.color)
            }
            tracks[spec.trackIndex].clips.append(clip)
            createdIds[i] = clip.id
        }
        for i in Set(specs.map(\.trackIndex)) where tracks.indices.contains(i) {
            tracks[i].clips.sort { $0.startFrame < $1.startFrame }
        }
        return createdIds.compactMap { $0 }
    }

    /// Places caption specs (all for track 0) on a new top track. Leaves the timeline unchanged when nothing is placed.
    @discardableResult
    public mutating func placeCaptionTrack(_ specs: [TextClipSpec], measure: TextMeasurer) rethrows -> [String] {
        var next = self
        next.tracks.insert(Track(type: .video), at: 0)
        let ids = try next.placeTextClips(specs, clearingRegions: false, measure: measure)
        if !ids.isEmpty { self = next }
        return ids
    }

    /// Text clip ids in a caption group, in timeline order. Empty if the group has no text clips.
    public func captionGroupTextClipIds(groupId: String) -> [String] {
        tracks.flatMap(\.clips).filter { $0.captionGroupId == groupId && $0.mediaType == .text }.map(\.id)
    }

    /// Text clip ids in the clip's caption group, or the clip's id if it has none.
    public func captionGroupTextClipIds(for clipId: String) -> [String] {
        guard let location = location(ofClip: clipId),
              let group = tracks[location.trackIndex].clips[location.clipIndex].captionGroupId else { return [clipId] }
        let ids = captionGroupTextClipIds(groupId: group)
        return ids.isEmpty ? [clipId] : ids
    }

    /// Each id expanded to the text clips of its caption group, or itself when it has none. One pass over the timeline.
    public func captionGroupTextClipIds(expanding clipIds: [String]) -> [String] {
        let requested = Set(clipIds)
        var groupByRequestedId: [String: String] = [:]
        for track in tracks {
            for clip in track.clips where requested.contains(clip.id) {
                if let group = clip.captionGroupId { groupByRequestedId[clip.id] = group }
            }
        }
        let groups = Set(groupByRequestedId.values)

        var seen = Set<String>()
        var result: [String] = []
        var groupsWithText = Set<String>()
        for track in tracks {
            for clip in track.clips {
                let included: Bool
                if let group = clip.captionGroupId, groups.contains(group) {
                    included = clip.mediaType == .text
                    if included { groupsWithText.insert(group) }
                } else {
                    included = requested.contains(clip.id)
                }
                if included, seen.insert(clip.id).inserted { result.append(clip.id) }
            }
        }

        for id in clipIds where !seen.contains(id) {
            if let group = groupByRequestedId[id], groupsWithText.contains(group) { continue }
            if seen.insert(id).inserted { result.append(id) }
        }
        return result
    }
}
