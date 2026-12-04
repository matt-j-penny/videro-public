import Foundation

extension AgentProjectState {
    public func captionCanTranscribe(_ clip: Clip) -> Bool {
        Self.canTranscribe(clip, media: media.first { $0.id == clip.mediaRef })
    }

    private static func canTranscribe(_ clip: Clip, media: MediaInfo?) -> Bool {
        guard clip.mediaType == .video || clip.mediaType == .audio else { return false }
        guard let media else { return true }
        return media.type == .audio || (media.type == .video && media.hasAudio)
    }

    public func captionTargets(ids: [String]) -> [Clip] {
        let clips = timeline.tracks.flatMap(\.clips)
        let selectedIds = Set(ids)
        let pool = ids.isEmpty ? clips : clips.filter { selectedIds.contains($0.id) }
        return captionTargets(in: pool, linkGroupsWithAudio: Self.linkGroupsWithAudio(in: pool), allowAnyMulticamMic: !ids.isEmpty)
    }

    /// Targets for a clip scope explicitly named by an agent tool. Like any explicit selection,
    /// this may choose any multicam mic; it additionally rejects a linked video when its
    /// audio-side clip exists elsewhere on the timeline.
    public func transcriptionTargets(clipIds: [String]) -> [Clip] {
        let clips = timeline.tracks.flatMap(\.clips)
        let selectedIds = Set(clipIds)
        return captionTargets(
            in: clips.filter { selectedIds.contains($0.id) },
            linkGroupsWithAudio: Self.linkGroupsWithAudio(in: clips),
            allowAnyMulticamMic: true
        )
    }

    public func captionTargets(trackIds: Set<String>) -> [Clip] {
        guard !trackIds.isEmpty else { return [] }
        return captionTargets(
            in: timeline.tracks.filter { trackIds.contains($0.id) }.flatMap(\.clips),
            linkGroupsWithAudio: Self.linkGroupsWithAudio(in: timeline.tracks.flatMap(\.clips)),
            allowAnyMulticamMic: true
        )
    }

    private static func linkGroupsWithAudio(in clips: [Clip]) -> Set<String> {
        Set(clips.filter { $0.mediaType == .audio }.compactMap(\.linkGroupId))
    }

    private func captionTargets(in pool: [Clip], linkGroupsWithAudio: Set<String>, allowAnyMulticamMic: Bool) -> [Clip] {
        let mediaById = Dictionary(media.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let groupsById = Dictionary(multicamGroups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return pool
            .filter { clip in
                guard Self.canTranscribe(clip, media: mediaById[clip.mediaRef]) else { return false }
                if let group = clip.multicamGroupId.flatMap({ groupsById[$0] }) {
                    return clip.mediaType == .audio
                        && (allowAnyMulticamMic || clip.mediaRef == group.master?.mediaRef)
                }
                guard clip.mediaType == .video, let groupId = clip.linkGroupId else { return true }
                return !linkGroupsWithAudio.contains(groupId)
            }
            .sorted { $0.startFrame < $1.startFrame }
    }
}

public enum TranscriptionScope: Equatable, Sendable {
    case automatic
    case clips(ids: [String])
    case track(id: String)

    public func targets(in project: AgentProjectState) -> [Clip] {
        switch self {
        case .automatic: project.captionTargets(ids: [])
        case .clips(let ids): project.transcriptionTargets(clipIds: ids)
        case .track(let id): project.captionTargets(trackIds: [id])
        }
    }
}

public struct TranscriptTargetSnapshot: Equatable, Sendable {
    let clipId: String
    let mediaRef: String
    let startFrame: Int
    let durationFrames: Int
    let trimStartFrame: Int
    let speed: Double

    init(_ clip: Clip) {
        clipId = clip.id
        mediaRef = clip.mediaRef
        startFrame = clip.startFrame
        durationFrames = clip.durationFrames
        trimStartFrame = clip.trimStartFrame
        speed = clip.speed
    }
}

/// What a get_transcript read covered, so remove_words can tell whether its word indices still apply.
public struct TranscriptSession: Sendable {
    /// The language the transcript was requested in, when the caller forced one.
    public let language: String?
    public let scope: TranscriptionScope
    public let timelineId: String
    let timelineFPS: Int
    let targetSnapshot: [TranscriptTargetSnapshot]

    public init(language: String?, scope: TranscriptionScope, project: AgentProjectState) {
        self.language = language
        self.scope = scope
        timelineId = project.timeline.id
        timelineFPS = project.timeline.fps
        targetSnapshot = scope.targets(in: project).map(TranscriptTargetSnapshot.init)
    }

    public func hasSameWordMapping(in project: AgentProjectState) -> Bool {
        timelineId == project.timeline.id
            && timelineFPS == project.timeline.fps
            && targetSnapshot == scope.targets(in: project).map(TranscriptTargetSnapshot.init)
    }

    /// The media each transcript this session needs comes from.
    public func mediaRefs(in project: AgentProjectState) -> [String] {
        var seen = Set<String>()
        return scope.targets(in: project).map(\.mediaRef).filter { seen.insert($0).inserted }
    }
}

/// Source-time transcripts by media id, plus the files that couldn't be transcribed and why.
public struct TranscriptSet {
    public var results: [String: TranscriptionResult]
    public var skipped: [[String: Any]]

    public init(results: [String: TranscriptionResult], skipped: [[String: Any]]) {
        self.results = results
        self.skipped = skipped
    }
}

public struct TimelineWord: Sendable {
    public let index: Int
    public let clipId: String
    public let trackIndex: Int
    public let clipStartFrame: Int
    public let clipEndFrame: Int
    public let text: String
    public let startFrame: Int
    public let endFrame: Int

    public init(index: Int, clipId: String, trackIndex: Int, clipStartFrame: Int, clipEndFrame: Int, text: String, startFrame: Int, endFrame: Int) {
        self.index = index
        self.clipId = clipId
        self.trackIndex = trackIndex
        self.clipStartFrame = clipStartFrame
        self.clipEndFrame = clipEndFrame
        self.text = text
        self.startFrame = startFrame
        self.endFrame = endFrame
    }
}

public struct TimelineTranscriptGroup {
    public let clipId: String
    public let trackIndex: Int
    public let clipStartFrame: Int
    public let clipEndFrame: Int
    public let words: ArraySlice<TimelineWord>
}

public struct TimelineTranscript {
    public let words: [TimelineWord]
    public let skipped: [[String: Any]]

    public init(words: [TimelineWord], skipped: [[String: Any]]) {
        self.words = words
        self.skipped = skipped
    }

    public func groups(clipId filter: String? = nil) -> [TimelineTranscriptGroup] {
        var groups: [TimelineTranscriptGroup] = []
        var i = words.startIndex
        while i < words.endIndex {
            let clipId = words[i].clipId
            var j = words.index(after: i)
            while j < words.endIndex, words[j].clipId == clipId { j = words.index(after: j) }
            if filter == nil || filter == clipId {
                groups.append(TimelineTranscriptGroup(
                    clipId: clipId,
                    trackIndex: words[i].trackIndex,
                    clipStartFrame: words[i].clipStartFrame,
                    clipEndFrame: words[i].clipEndFrame,
                    words: words[i..<j]
                ))
            }
            i = j
        }
        return groups
    }

    public func responsePayload(
        fps: Int, clipId: String?, startFrame: Int?, endFrame: Int?, maxWords: Int, segments: Bool = false
    ) -> [String: Any] {
        var clipsOut: [[String: Any]] = []
        var totalWords = 0
        var remaining = maxWords
        var lastEnd: Int?

        for group in groups(clipId: clipId) {
            var visible: [TimelineWord] = []
            for word in group.words {
                if let startFrame, word.endFrame <= startFrame { continue }
                if let endFrame, word.startFrame >= endFrame { continue }
                totalWords += 1
                guard remaining > 0 else { continue }
                visible.append(word)
                remaining -= 1
                lastEnd = word.endFrame
            }
            guard !visible.isEmpty else { continue }
            var clipOut: [String: Any] = [
                "clipId": group.clipId,
                "trackIndex": group.trackIndex,
                "startFrame": group.clipStartFrame,
                "endFrame": group.clipEndFrame,
            ]
            if segments {
                clipOut["segments"] = Self.segmentRows(visible, fps: fps)
            } else {
                clipOut["words"] = visible.map { [$0.index, $0.text, $0.startFrame, $0.endFrame] }
            }
            clipsOut.append(clipOut)
        }

        var out: [String: Any] = [
            "fps": fps,
            "timing": "projectFrames",
            "clips": clipsOut,
        ]
        if segments {
            out["segmentFormat"] = ["firstWordIndex", "text", "start", "end"]
        } else {
            out["wordFormat"] = ["index", "text", "start", "end"]
        }
        if totalWords > maxWords {
            out["totalWords"] = totalWords
            if let lastEnd {
                out["nextStartFrame"] = lastEnd
                out["wordsNote"] = "First \(maxWords) of \(totalWords) words. Continue with startFrame = nextStartFrame."
            }
        }
        if !skipped.isEmpty { out["skipped"] = skipped }
        return out
    }

    /// Sentence-ish rows for comprehension reads; firstWordIndex is the handle back into word mode.
    private static func segmentRows(_ words: [TimelineWord], fps: Int) -> [[Any]] {
        var rows: [[Any]] = []
        var run: [TimelineWord] = []
        func flush() {
            guard let first = run.first, let last = run.last else { return }
            rows.append([first.index, run.map(\.text).joined(separator: " "), first.startFrame, last.endFrame])
            run.removeAll()
        }
        for word in words {
            if let last = run.last,
               word.startFrame - last.endFrame > fps || run.count >= 48 {
                flush()
            }
            run.append(word)
            if word.text.hasSuffix(".") || word.text.hasSuffix("!") || word.text.hasSuffix("?") {
                flush()
            }
        }
        flush()
        return rows
    }
}

/// A parsed remove_words request, validated before any transcript is fetched.
public struct RemoveWordsRequest: Sendable {
    public let spans: [(Int, Int)]?
    public let matches: Set<String>?
    public let aggressiveness: CutAggressiveness

    public init(spans: [(Int, Int)]?, matches: Set<String>?, aggressiveness: CutAggressiveness) {
        self.spans = spans
        self.matches = matches
        self.aggressiveness = aggressiveness
    }
}

/// get_transcript and remove_words: the transcript in project frames, and cuts by word.
public enum TranscriptTools {
    public static let transcriptWordLimit = 10000
    /// How far a cut edge may move into the removed words to find quiet audio.
    private static let cutSnapSlackMs: Double = 80
    /// How far a cut edge may move to reach a real pause; on-device word timings drift by up to ~300 ms.
    private static let pauseReachMs: Double = 400
    /// The shortest quiet run that counts as a pause rather than a consonant gap.
    private static let pauseMs: Double = 100

    public static func scope(_ project: AgentProjectState, _ args: [String: Any], path: String) throws -> TranscriptionScope {
        let timeline = project.timeline
        let clipId = args.string("clipId")
        guard let rawTrackIndex = args["trackIndex"] else {
            guard let clipId else { return .automatic }
            guard timeline.location(ofClip: clipId) != nil else {
                throw ToolError("Clip \(clipId) not found.")
            }
            let scope = TranscriptionScope.clips(ids: [clipId])
            if !scope.targets(in: project).isEmpty { return scope }
            if let linked = linkedAudioScope(for: [clipId], project: project) { return linked }
            throw ToolError("Clip \(clipId) has no transcribable audio.")
        }
        guard clipId == nil else {
            throw ToolError("\(path): pass either clipId or trackIndex, not both.")
        }
        guard let trackIndex = exactJSONInt(rawTrackIndex) else {
            throw ToolError("\(path): trackIndex must be an integer.")
        }
        guard timeline.tracks.indices.contains(trackIndex) else {
            let validRange = timeline.tracks.isEmpty
                ? "the timeline has no tracks"
                : "valid range: 0..\(timeline.tracks.count - 1)"
            throw ToolError("\(path): trackIndex \(trackIndex) is out of range (\(validRange)).")
        }
        let track = timeline.tracks[trackIndex]
        let scope = TranscriptionScope.track(id: track.id)
        if !scope.targets(in: project).isEmpty { return scope }
        if let linked = linkedAudioScope(for: track.clips.map(\.id), project: project) { return linked }
        throw ToolError("\(path): track \(trackIndex) has no transcribable audio.")
    }

    private static func linkedAudioScope(for clipIds: [String], project: AgentProjectState) -> TranscriptionScope? {
        let partnerIds = clipIds.flatMap { project.timeline.linkedPartnerIds(of: $0) }
        guard !partnerIds.isEmpty else { return nil }
        let scope = TranscriptionScope.clips(ids: partnerIds)
        return scope.targets(in: project).isEmpty ? nil : scope
    }

    /// Validates get_transcript's arguments and resolves what it reads, before any transcript is fetched.
    public static func getTranscriptSession(_ project: AgentProjectState, _ args: [String: Any], language: String?) throws -> TranscriptSession {
        try validateUnknownKeys(
            args,
            allowed: ["startFrame", "endFrame", "clipId", "trackIndex", "wordTimestamps", "language", "granularity"],
            path: "get_transcript"
        )
        _ = try TimelineReading.frameWindow(args)
        let granularity = args.string("granularity") ?? "words"
        guard granularity == "words" || granularity == "segments" else {
            throw ToolError("granularity must be 'words' or 'segments' (got '\(granularity)')")
        }
        return TranscriptSession(language: language, scope: try scope(project, args, path: "get_transcript"), project: project)
    }

    public static func getTranscript(_ project: AgentProjectState, _ args: [String: Any], session: TranscriptSession, transcripts: TranscriptSet) throws -> String {
        let window = try TimelineReading.frameWindow(args)
        let transcript = timelineTranscript(project, session: session, transcripts: transcripts)
        let out = transcript.responsePayload(
            fps: project.timeline.fps,
            clipId: args.string("clipId"),
            startFrame: window?.lowerBound,
            endFrame: window?.upperBound,
            maxWords: transcriptWordLimit,
            segments: args.string("granularity") == "segments"
        )
        guard let json = agentJSONString(out) else { throw ToolError("Failed to encode transcript") }
        return json
    }

    public static func timelineTranscript(_ project: AgentProjectState, session: TranscriptSession, transcripts: TranscriptSet) -> TimelineTranscript {
        let timeline = project.timeline
        let fps = timeline.fps
        var words: [TimelineWord] = []
        for clip in session.scope.targets(in: project).sorted(by: { $0.startFrame < $1.startFrame }) {
            guard let loc = timeline.location(ofClip: clip.id), let transcript = transcripts.results[clip.mediaRef] else { continue }
            for row in timelineRows(from: transcript, clip: clip, fps: fps) {
                words.append(TimelineWord(
                    index: words.count,
                    clipId: clip.id,
                    trackIndex: loc.trackIndex,
                    clipStartFrame: clip.startFrame,
                    clipEndFrame: clip.endFrame,
                    text: row.text,
                    startFrame: row.start,
                    endFrame: row.end
                ))
            }
        }
        return TimelineTranscript(words: words, skipped: transcripts.skipped)
    }

    private static func timelineRows(from transcript: TranscriptionResult, clip: Clip, fps: Int) -> [(start: Int, end: Int, text: String)] {
        let visible = clip.visibleSourceFrames
        let rate = Double(fps)
        let rows = transcript.words.compactMap { word -> (start: Int, end: Int, text: String)? in
            guard let start = word.start, let end = word.end else { return nil }
            let midFrame = (start + end) / 2 * rate
            guard midFrame >= visible.start, midFrame < visible.end,
                  let frameSpan = spanFrames(start: start, end: end, clip: clip, fps: fps) else { return nil }
            return (frameSpan.start, frameSpan.end, word.text)
        }
        return rows.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
    }

    /// Source seconds → the project frames the clip shows them at; nil when trimmed out.
    public static func spanFrames(start: Double, end: Double, clip: Clip, fps: Int) -> (start: Int, end: Int)? {
        let rate = Double(fps)
        let visible = clip.visibleSourceFrames
        let startFrame = max(start * rate, visible.start)
        let endFrame = min(end * rate, visible.end)
        guard endFrame > startFrame else { return nil }
        func toTimeline(_ sourceFrame: Double) -> Int {
            Int((Double(clip.startFrame) + (sourceFrame - visible.start) / max(clip.speed, 0.0001)).rounded())
        }
        let mappedStart = toTimeline(startFrame)
        return (mappedStart, max(mappedStart, toTimeline(endFrame)))
    }

    public static func msToFrames(_ ms: Double, fps: Int) -> Int {
        Int((ms / 1000 * Double(fps)).rounded())
    }

    // MARK: - remove_words

    public static func removeWordsRequest(_ args: [String: Any]) throws -> RemoveWordsRequest {
        try validateUnknownKeys(args, allowed: ["words", "matches", "cutAggressiveness", "language"], path: "remove_words")
        let rawWords = args["words"] as? [Any]
        let rawMatches = args["matches"] as? [Any]
        if rawWords?.isEmpty == true || rawMatches?.isEmpty == true {
            throw ToolError("remove_words: words or matches must not be empty.")
        }
        guard rawWords != nil || rawMatches != nil else {
            throw ToolError("Missing 'words' or 'matches'. Pass word indices from get_transcript, e.g. [5, [12, 18]], or exact words like [\"um\", \"uh\"].")
        }
        guard rawWords == nil || rawMatches == nil else {
            throw ToolError("remove_words: pass either words or matches, not both.")
        }
        let aggressiveness: CutAggressiveness
        if let raw = args.string("cutAggressiveness") {
            guard let a = CutAggressiveness(rawValue: raw) else {
                throw ToolError("cutAggressiveness must be one of: \(CutAggressiveness.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            aggressiveness = a
        } else {
            aggressiveness = .balanced
        }
        return RemoveWordsRequest(
            spans: try rawWords.map(parseWordSpans),
            matches: try rawMatches.map(parseWordMatches),
            aggressiveness: aggressiveness
        )
    }

    /// The transcript remove_words cuts against: the last get_transcript's when its word indices still apply.
    public static func removeWordsSession(
        _ project: AgentProjectState,
        _ request: RemoveWordsRequest,
        remembered: TranscriptSession?,
        language: String?
    ) throws -> TranscriptSession {
        if let remembered, remembered.timelineId == project.timeline.id {
            if request.spans != nil, !remembered.hasSameWordMapping(in: project) {
                throw ToolError("The timeline sources from the previous get_transcript have changed. Call get_transcript again before remove_words.")
            }
            return remembered
        }
        if request.spans != nil, remembered != nil {
            throw ToolError("The previous get_transcript belongs to a different timeline. Call get_transcript again before remove_words.")
        }
        return TranscriptSession(language: language, scope: .automatic, project: project)
    }

    private static func selection(_ request: RemoveWordsRequest, in words: [TimelineWord]) throws -> (selected: Set<Int>, ignored: [Int]) {
        guard !words.isEmpty else { throw ToolError("No transcribable speech on the timeline.") }
        var selected = Set<Int>(), ignored: [Int] = []
        let maxIndex = words.count - 1
        if let spans = request.spans {
            for (a, b) in spans {
                let lo = min(a, b), hi = max(a, b)
                // Clamp to the valid transcript range so an out-of-range span can't iterate billions of times.
                if hi < 0 || lo > maxIndex { ignored.append(lo); continue }
                if lo < 0 { ignored.append(lo) }
                if hi > maxIndex { ignored.append(hi) }
                for idx in max(0, lo)...min(maxIndex, hi) { selected.insert(idx) }
            }
            guard !selected.isEmpty else {
                throw ToolError("None of the requested word indices are in range 0...\(maxIndex). Re-read get_transcript.")
            }
        } else if let matches = request.matches {
            for word in words where matches.contains(normalizedWordMatch(word.text)) {
                selected.insert(word.index)
            }
            guard !selected.isEmpty else {
                throw ToolError("No transcript words matched: \(matches.sorted().joined(separator: ", ")). Re-read get_transcript or pass exact word indices.")
            }
        }
        return (selected, ignored)
    }

    /// Clips remove_words will cut, so the caller can measure their loudness before cutting.
    public static func removeWordsClipIds(_ request: RemoveWordsRequest, transcript: TimelineTranscript) throws -> [String] {
        let selected = try selection(request, in: transcript.words).selected
        return transcript.groups().filter { $0.words.contains { selected.contains($0.index) } }.map(\.clipId)
    }

    /// Cuts the selected words; `loudness` (peak level per timeline frame, by clip id) lets edges move into quiet audio.
    public static func removeWords(
        _ project: AgentProjectState,
        _ request: RemoveWordsRequest,
        transcript: TimelineTranscript,
        loudness: [String: (start: Int, frames: [Float])]
    ) throws -> AgentEdit {
        let timeline = project.timeline
        let (selected, ignored) = try selection(request, in: transcript.words)
        let fps = timeline.fps
        let keepGapFrames = msToFrames(request.aggressiveness.keptGapMs, fps: fps)
        var removedTexts: [String] = []
        var rangesByTrack: [Int: [FrameRange]] = [:]
        var involvedClips: [String] = []
        for group in transcript.groups() {
            guard group.words.contains(where: { selected.contains($0.index) }) else { continue }
            removedTexts.append(contentsOf: group.words.filter { selected.contains($0.index) && $0.endFrame > $0.startFrame }.map(\.text))
            let plan = group.words.map {
                WordCutPlanner.Word(startFrame: $0.startFrame, endFrame: $0.endFrame, selected: selected.contains($0.index))
            }
            let cuts = WordCutPlanner.cuts(
                words: plan, clipStart: group.clipStartFrame, clipEnd: group.clipEndFrame, keepGapFrames: keepGapFrames,
                slackFrames: msToFrames(cutSnapSlackMs, fps: fps)
            )
            let ranges: [FrameRange]
            if let level = loudness[group.clipId] {
                ranges = WordCutPlanner.snapToQuiet(
                    cuts, loudness: level.frames, loudnessStart: level.start,
                    reachFrames: msToFrames(pauseReachMs, fps: fps), pauseFrames: max(2, msToFrames(pauseMs, fps: fps))
                )
            } else {
                ranges = RippleEngine.mergeRanges(cuts.map(\.range))
            }
            if !ranges.isEmpty {
                rangesByTrack[group.trackIndex, default: []].append(contentsOf: ranges)
                involvedClips.append(group.clipId)
            }
        }
        guard !rangesByTrack.isEmpty else {
            throw ToolError("The selected words resolved to no removable frames. Re-read get_transcript.")
        }

        // Cut one track; the ripple carries its linked A/V partners across the same span.
        let primaryTrack: Int
        if rangesByTrack.count == 1 {
            primaryTrack = rangesByTrack.first!.key
        } else {
            // Multiple tracks are only coherent as one linked unit (e.g. camera + mic); otherwise
            // cutting them together breaks alignment.
            let groupIds: [String] = involvedClips.compactMap { id in
                timeline.location(ofClip: id).flatMap { timeline.tracks[$0.trackIndex].clips[$0.clipIndex].linkGroupId }
            }
            guard groupIds.count == involvedClips.count, Set(groupIds).count == 1 else {
                let tracks = rangesByTrack.keys.sorted().map(String.init).joined(separator: ", ")
                throw ToolError("Selected words span multiple unlinked tracks (\(tracks)). Remove words one track at a time — linked video/audio is cut automatically. If these tracks are the same source (e.g. camera + mic), link them into one unit first.")
            }
            primaryTrack = rangesByTrack.keys.min()!
        }

        var next = timeline
        let outcome = next.rippleDeleteRanges(
            onTrack: primaryTrack,
            ranges: rangesByTrack[primaryTrack]!,
            ripplingMarkers: project.ripplesMarkers,
            multicamGroups: project.multicamGroups
        )
        guard case .ok(let report) = outcome else {
            if case .refused(let reason) = outcome { throw ToolError("Ripple delete refused: \(reason)") }
            throw ToolError("Ripple delete refused.")
        }

        var extra: [String: Any] = [
            "removedWords": removedTexts.count, "removedFrames": report.removedFrames,
            "cutAggressiveness": request.aggressiveness.rawValue,
        ]
        let preview = removedTexts.prefix(24).joined(separator: " ")
        if !preview.isEmpty { extra["removedText"] = removedTexts.count > 24 ? preview + " …" : preview }
        if !ignored.isEmpty { extra["indicesIgnored"] = ignored.sorted() }
        return AgentEdit(
            actionName: "Remove Words (Agent)",
            timeline: next,
            extra: extra,
            notes: ["Word indices shifted — re-read get_transcript before another remove_words."]
        )
    }

    public static func parseWordSpans(_ raw: [Any]) throws -> [(Int, Int)] {
        try raw.enumerated().map { i, element in
            if let n = intFromAny(element) { return (n, n) }
            guard let pair = element as? [Any], pair.count == 2,
                  let a = intFromAny(pair[0]), let b = intFromAny(pair[1]) else {
                throw ToolError("words[\(i)]: expected an integer index or an [start, end] pair.")
            }
            return (a, b)
        }
    }

    public static func parseWordMatches(_ raw: [Any]) throws -> Set<String> {
        let matches = try raw.enumerated().map { i, element in
            guard let text = element as? String else {
                throw ToolError("matches[\(i)]: expected a string.")
            }
            let normalized = normalizedWordMatch(text)
            guard !normalized.isEmpty else {
                throw ToolError("matches[\(i)]: expected a non-empty word.")
            }
            return normalized
        }
        return Set(matches)
    }

    public static func normalizedWordMatch(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).lowercased()
    }

    private static func intFromAny(_ v: Any) -> Int? {
        if let i = v as? Int { return i }
        if let n = v as? NSNumber { return n.intValue }
        if let d = v as? Double, d.rounded() == d { return safeInt(d) }
        return nil
    }
}
