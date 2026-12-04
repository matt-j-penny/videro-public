import Foundation

public struct RoughCutResult: Sendable {
    public let timeline: Timeline
    public let removedWords: Int
    public let pausesRemoved: Int
}

/// The one-click rough cut: what it cuts without judgment, and the cut itself.
public enum RoughCutPlan {
    static let longestRepeatWords = 4

    /// Cuts each dialogue track's bad takes, then tightens it from the waveform. Source audio is keyed by media ref.
    public static func cut(
        _ project: AgentProjectState,
        transcripts: [String: TranscriptionResult],
        envelopes: [String: AudioEnvelope],
        vocalNoises: [String: [ClosedRange<Double>]],
        cutting: EditingProfile.Cutting
    ) throws -> RoughCutResult {
        var project = project
        let set = TranscriptSet(results: transcripts, skipped: [])
        func transcript() -> TimelineTranscript {
            let session = TranscriptSession(language: nil, scope: .automatic, project: project)
            return TranscriptTools.timelineTranscript(project, session: session, transcripts: set)
        }
        let tracks = dialogueTrackIndices(transcript(), in: project.timeline)
        guard !tracks.isEmpty else { throw ToolError("The timeline has no transcribed dialogue on an audio track.") }
        var removedWords = 0, pausesRemoved = 0
        for trackIndex in tracks {
            try Task.checkCancellation()
            let words = transcript()
            let spoken = words.words.filter { $0.trackIndex == trackIndex && $0.endFrame > $0.startFrame }
            let indices = badTakeWordIndices(spoken, fillerWords: cutting.fillerWords)
            if !indices.isEmpty {
                let request = RemoveWordsRequest(spans: indices.map { ($0, $0) }, matches: nil, aggressiveness: .balanced)
                let clips = project.timeline.tracks[trackIndex].clips
                let edit = try TranscriptTools.removeWords(
                    project, request, transcript: words, loudness: loudness(of: clips, fps: project.timeline.fps, envelopes: envelopes)
                )
                project.timeline = edit.timeline
                removedWords += edit.extra["removedWords"] as? Int ?? 0
            }
            let request = try TightenCutsTools.request(
                project, ["trackIndex": trackIndex], defaults: cutting.handles, defaultMinimumPause: cutting.minimumPauseSeconds
            )
            let fps = project.timeline.fps
            let silenced = VocalNoise.silencing(
                loudness(of: request.clips, fps: fps, envelopes: envelopes), clips: request.clips, fps: fps, noises: vocalNoises
            )
            if case .edited(let edit) = try TightenCutsTools.tighten(project, request, loudness: silenced.loudness) {
                project.timeline = edit.timeline
                pausesRemoved += edit.extra["pausesRemoved"] as? Int ?? 0
            }
        }
        return RoughCutResult(timeline: project.timeline, removedWords: removedWords, pausesRemoved: pausesRemoved)
    }

    private static func loudness(
        of clips: [Clip], fps: Int, envelopes: [String: AudioEnvelope]
    ) -> [String: (start: Int, frames: [Float])] {
        var loudness: [String: (start: Int, frames: [Float])] = [:]
        for clip in clips {
            guard let envelope = envelopes[clip.mediaRef],
                  let frames = ClipLoudness.frames(of: clip, fps: fps, sourceEnvelope: envelope) else { continue }
            loudness[clip.id] = frames
        }
        return loudness
    }

    /// Audio tracks with speech, in track order; a track that speaks over a busier one is left to that track.
    public static func dialogueTrackIndices(_ transcript: TimelineTranscript, in timeline: Timeline) -> [Int] {
        let groups = transcript.groups().filter {
            timeline.tracks.indices.contains($0.trackIndex) && timeline.tracks[$0.trackIndex].type == .audio
        }
        let byTrack = Dictionary(grouping: groups, by: \.trackIndex)
        let wordCounts = byTrack.mapValues { $0.reduce(0) { $0 + $1.words.count } }
        let ranked = byTrack.keys.sorted {
            let a = wordCounts[$0, default: 0], b = wordCounts[$1, default: 0]
            return a != b ? a > b : $0 < $1
        }
        var kept: [Int] = []
        // ponytail: pairwise clip overlap scan; index clip spans by frame if tracks reach thousands of clips.
        for track in ranked where !kept.contains(where: { speaksOver(byTrack[track, default: []], byTrack[$0, default: []]) }) {
            kept.append(track)
        }
        return kept.sorted()
    }

    /// Word indices to cut from one track's words: fillers, and the first copy of a 2–4-word phrase said twice back to back.
    public static func badTakeWordIndices(_ words: [TimelineWord], fillerWords: [String]) -> [Int] {
        // ponytail: single-word repeats are kept ("that that" is often grammatical); the AI rough cut judges those.
        let fillers = Set(fillerWords.map(TranscriptTools.normalizedWordMatch).filter { !$0.isEmpty })
        let text = words.map { TranscriptTools.normalizedWordMatch($0.text) }
        var cut: [Int] = []
        var i = 0
        while i < words.count {
            if fillers.contains(text[i]) {
                cut.append(words[i].index)
                i += 1
            } else if let length = repeatLength(at: i, text: text, words: words) {
                cut.append(contentsOf: words[i..<i + length].map(\.index))
                i += length
            } else {
                i += 1
            }
        }
        return cut
    }

    private static func repeatLength(at start: Int, text: [String], words: [TimelineWord]) -> Int? {
        for length in stride(from: longestRepeatWords, through: 2, by: -1) where start + 2 * length <= words.count {
            let first = text[start..<start + length], second = text[start + length..<start + 2 * length]
            guard !first.contains(""), first.elementsEqual(second),
                  words[start..<start + 2 * length].allSatisfy({ $0.clipId == words[start].clipId }) else { continue }
            return length
        }
        return nil
    }

    private static func speaksOver(_ a: [TimelineTranscriptGroup], _ b: [TimelineTranscriptGroup]) -> Bool {
        a.contains { x in b.contains { y in x.clipStartFrame < y.clipEndFrame && y.clipStartFrame < x.clipEndFrame } }
    }
}
