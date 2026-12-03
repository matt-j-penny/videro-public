import Foundation

/// One phrase of the timeline's dialogue, or one caption cue, where it plays on the timeline.
public struct TimelineTranscriptRow: Identifiable, Sendable, Equatable {
    public let id: String
    public let clipId: String
    public let text: String
    public let startFrame: Int
    public let endFrame: Int

    public init(id: String, clipId: String, text: String, startFrame: Int, endFrame: Int) {
        self.id = id
        self.clipId = clipId
        self.text = text
        self.startFrame = startFrame
        self.endFrame = endFrame
    }

    public var durationFrames: Int { endFrame - startFrame }

    /// Seconds to one decimal, as the Index tab labels a row; nil without a duration or frame rate.
    public func durationLabel(fps: Int) -> String? {
        guard durationFrames > 0, fps > 0 else { return nil }
        let seconds = Double(durationFrames) / Double(fps)
        guard seconds.isFinite else { return nil }
        return String(format: "%.1fs", seconds)
    }
}

/// The Index tab's transcript: dialogue phrases from transcripts, or one caption group's cues, in timeline order.
public struct TimelineTranscriptDocument: Sendable {
    public let fps: Int
    public let rows: [TimelineTranscriptRow]
    public let sourceTrackId: String?
    public let sourceCaptionGroupId: String?

    public init(fps: Int, rows: [TimelineTranscriptRow], sourceTrackId: String?, sourceCaptionGroupId: String?) {
        self.fps = fps
        self.rows = rows
        self.sourceTrackId = sourceTrackId
        self.sourceCaptionGroupId = sourceCaptionGroupId
    }

    /// The phrases each target clip speaks, placed where the clip plays; targets without a transcript add nothing.
    public static func dialogue(
        targets: [Clip],
        results: [String: TranscriptionResult],
        fps: Int
    ) -> TimelineTranscriptDocument {
        let rows = targets.flatMap { clip -> [TimelineTranscriptRow] in
            guard let result = results[clip.mediaRef] else { return [] }
            let phrases = CaptionTranscriptMapper.phrases(
                for: clip, result: result, fps: fps, maxWords: nil, maxCharacters: nil, fits: { _ in true }
            )
            return CaptionBuilder.specs(
                for: phrases, sourceClip: clip, trackIndex: 0, fps: fps, style: .caption, captionGroupId: nil
            ).enumerated().map { index, spec in
                TimelineTranscriptRow(
                    id: "\(clip.id):\(index):\(spec.startFrame)",
                    clipId: clip.id,
                    text: spec.content,
                    startFrame: spec.startFrame,
                    endFrame: spec.startFrame + spec.durationFrames
                )
            }
        }
        .sorted { ($0.startFrame, $0.id) < ($1.startFrame, $1.id) }
        return TimelineTranscriptDocument(fps: fps, rows: rows, sourceTrackId: nil, sourceCaptionGroupId: nil)
    }

    /// The dialogue of the track whose targets speak the most words; nil when none speaks.
    public static func dominantSpeech(
        in timeline: Timeline,
        targets: [Clip],
        results: [String: TranscriptionResult]
    ) -> TimelineTranscriptDocument? {
        let trackIdByClip = Dictionary(
            timeline.tracks.flatMap { track in track.clips.map { ($0.id, track.id) } },
            uniquingKeysWith: { first, _ in first }
        )
        let placed = targets.compactMap { clip in trackIdByClip[clip.id].map { (trackId: $0, clip: clip) } }
        guard let winner = CaptionTranscriptMapper.dominantSpeechTrackId(placed, results: results, fps: timeline.fps) else {
            return nil
        }
        return dialogue(targets: placed.filter { $0.trackId == winner }.map(\.clip), results: results, fps: timeline.fps)
    }

    /// One document per caption group, visible tracks first, each group's cues in timeline order.
    public static func captionGroups(in timeline: Timeline) -> [TimelineTranscriptDocument] {
        let tracks = timeline.tracks.filter { !$0.hidden } + timeline.tracks.filter(\.hidden)
        var documents: [TimelineTranscriptDocument] = []
        for track in tracks {
            var seen: Set<String> = []
            let groupIds = track.clips.compactMap(\.captionGroupId).filter { seen.insert($0).inserted }
            for groupId in groupIds {
                let rows = track.clips
                    .filter { $0.mediaType == .text && $0.captionGroupId == groupId }
                    .sorted { ($0.startFrame, $0.id) < ($1.startFrame, $1.id) }
                    .map {
                        TimelineTranscriptRow(
                            id: $0.id, clipId: $0.id, text: $0.textContent ?? "", startFrame: $0.startFrame, endFrame: $0.endFrame
                        )
                    }
                documents.append(TimelineTranscriptDocument(
                    fps: timeline.fps, rows: rows, sourceTrackId: track.id, sourceCaptionGroupId: groupId
                ))
            }
        }
        return documents
    }
}

/// Finds the row playing at a frame in rows sorted by start frame.
public struct TimelineTranscriptPlayheadIndex: Sendable {
    private let rows: [TimelineTranscriptRow]
    private let longestEndingRowByPrefix: [Int]

    public init(sortedRows rows: [TimelineTranscriptRow]) {
        self.rows = rows
        var longestEndingRowByPrefix: [Int] = []
        if !rows.isEmpty {
            var longestEndingIndex = 0
            for index in rows.indices {
                if rows[index].endFrame >= rows[longestEndingIndex].endFrame {
                    longestEndingIndex = index
                }
                longestEndingRowByPrefix.append(longestEndingIndex)
            }
        }
        self.longestEndingRowByPrefix = longestEndingRowByPrefix
    }

    /// The latest-starting row containing `frame`, else the longest-running earlier row that does.
    public func currentRow(at frame: Int) -> TimelineTranscriptRow? {
        var lowerBound = 0
        var upperBound = rows.count
        while lowerBound < upperBound {
            let midpoint = lowerBound + (upperBound - lowerBound) / 2
            if rows[midpoint].startFrame <= frame {
                lowerBound = midpoint + 1
            } else {
                upperBound = midpoint
            }
        }

        guard lowerBound > 0 else { return nil }
        let latestIndex = lowerBound - 1
        let latest = rows[latestIndex]
        if frame < latest.endFrame { return latest }

        guard latestIndex > 0 else { return nil }
        let fallback = rows[longestEndingRowByPrefix[latestIndex - 1]]
        return frame < fallback.endFrame ? fallback : nil
    }
}
