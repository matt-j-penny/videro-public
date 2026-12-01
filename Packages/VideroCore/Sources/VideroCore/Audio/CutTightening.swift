import Foundation

/// Frames of quiet kept before a clip's first sound and after its last sound at an edit point.
public struct CutHandles: Equatable, Sendable {
    public static let `default` = CutHandles(before: 2, after: 2)
    public static let range = 0...12

    public var before: Int
    public var after: Int

    public init(before: Int, after: Int) {
        self.before = before
        self.after = after
    }
}

/// Plans tighten_cuts from the waveform alone: removes long pauses and trims the quiet at each edit point to the handles.
public enum CutTightening {
    public struct Plan: Equatable, Sendable {
        /// Timeline ranges to ripple-delete, merged and sorted.
        public let ranges: [FrameRange]
        public let edgesTrimmed: Int
        public let pausesRemoved: Int
        /// Short clips with no audible sound at all, removed whole.
        public let scrapClipIds: [String]
    }

    /// `clips` are one track's clips; `loudness` holds ClipLoudness.frames by clip id, and a clip without
    /// an entry is left alone. Quiet runs of at least `minimumPauseFrames` inside a clip are cut down to the
    /// handles, except in multicam clips, where another mic may be speaking. Nil when the audio has no level variation.
    public static func plan(
        clips: [Clip],
        loudness: [String: (start: Int, frames: [Float])],
        handles: CutHandles,
        minimumPauseFrames: Int? = nil,
        scrapMaximumFrames: Int
    ) -> Plan? {
        let clips = clips.filter { $0.durationFrames > 0 }.sorted { $0.startFrame < $1.startFrame }
        let measured = clips.compactMap { loudness[$0.id] }
        guard let quiet = DialogueLoudness.quietThreshold(measured.flatMap(\.frames)) else { return nil }

        var ranges: [FrameRange] = []
        var edgesTrimmed = 0
        var pausesRemoved = 0
        var scraps: [String] = []
        for (i, clip) in clips.enumerated() {
            guard let level = loudness[clip.id], level.frames.count == clip.durationFrames else { continue }
            guard let first = level.frames.firstIndex(where: { $0 > quiet }),
                  let last = level.frames.lastIndex(where: { $0 > quiet }) else {
                if clip.durationFrames <= scrapMaximumFrames {
                    ranges.append(FrameRange(start: clip.startFrame, end: clip.endFrame))
                    scraps.append(clip.id)
                }
                continue
            }
            if let minimumPauseFrames, clip.multicamGroupId == nil {
                var runStart = first + 1
                while runStart < last {
                    guard level.frames[runStart] <= quiet else { runStart += 1; continue }
                    var runEnd = runStart
                    while runEnd < last, level.frames[runEnd] <= quiet { runEnd += 1 }
                    let cutStart = runStart + handles.after, cutEnd = runEnd - handles.before
                    if runEnd - runStart >= minimumPauseFrames, cutStart < cutEnd {
                        ranges.append(FrameRange(start: clip.startFrame + cutStart, end: clip.startFrame + cutEnd))
                        pausesRemoved += 1
                    }
                    runStart = runEnd
                }
            }
            let headIsCut = i == 0 || !continues(clips[i - 1], into: clip)
            let tailIsCut = i == clips.count - 1 || !continues(clip, into: clips[i + 1])
            if headIsCut, first > handles.before {
                ranges.append(FrameRange(start: clip.startFrame, end: clip.startFrame + first - handles.before))
                edgesTrimmed += 1
            }
            let tailQuiet = clip.durationFrames - 1 - last
            if tailIsCut, tailQuiet > handles.after {
                ranges.append(FrameRange(start: clip.endFrame - (tailQuiet - handles.after), end: clip.endFrame))
                edgesTrimmed += 1
            }
        }
        return Plan(
            ranges: RippleEngine.mergeRanges(ranges),
            edgesTrimmed: edgesTrimmed,
            pausesRemoved: pausesRemoved,
            scrapClipIds: scraps
        )
    }

    /// True when `next` plays straight on from `previous` with nothing cut between them.
    static func continues(_ previous: Clip, into next: Clip) -> Bool {
        previous.mediaRef == next.mediaRef
            && previous.endFrame == next.startFrame
            && previous.speed == next.speed
            && previous.trimStartFrame + Int((Double(previous.durationFrames) * previous.speed).rounded()) == next.trimStartFrame
    }
}
