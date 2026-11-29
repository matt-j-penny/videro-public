import CoreGraphics
import Foundation

extension EditorViewModel {
    struct CaptionRequest {
        var sourceClipIds: [String] = []
        var autoDetect: Bool = false
        var style: TextStyle = .caption
        var center: CGPoint = AppTheme.Caption.defaultCenter
        var textCase: CaptionCase = .auto
        var censorProfanity: Bool = false
        var locale: Locale? = nil
        var maxWords: Int? = nil
        var maxCharacters: Int? = nil
        var gapSettings: CaptionGapSettings = .default
        /// Animation applied to every generated caption clip (timed from the transcript).
        var animation: TextAnimation = TextAnimation()
    }

    struct TimelineTranscriptRow: Identifiable, Sendable, Equatable {
        let id: String
        let clipId: String
        let text: String
        let startFrame: Int
        let endFrame: Int

        var durationFrames: Int { endFrame - startFrame }
    }

    struct TimelineTranscriptDocument: Sendable {
        let fps: Int
        let rows: [TimelineTranscriptRow]
        let sourceTrackId: String?
        let sourceCaptionGroupId: String?
    }

    enum CaptionCase: String, CaseIterable, Sendable {
        case auto, upper, lower

        var label: String {
            self == .auto ? "Auto" : fontCase.label
        }

        func apply(_ s: String) -> String {
            fontCase.apply(to: s)
        }

        var fontCase: TextStyle.FontCase {
            switch self {
            case .auto: .mixed
            case .upper: .uppercase
            case .lower: .lowercase
            }
        }
    }

    enum CaptionError: LocalizedError {
        case noSource, timelineChanged

        var errorDescription: String? {
            switch self {
            case .noSource: "No audio clips to caption."
            case .timelineChanged: "The timeline changed while captions were being prepared. Try again."
            }
        }
    }

    func captionCanTranscribe(_ clip: Clip) -> Bool {
        agentProjectState.captionCanTranscribe(clip)
    }

    func captionUsesVideoAudioExtraction(for clip: Clip) -> Bool {
        let assetType = mediaAssets.first(where: { $0.id == clip.mediaRef })?.type
        return assetType == .video || (assetType == nil && clip.mediaType == .video)
    }

    func captionTargets(ids: [String]) -> [Clip] {
        agentProjectState.captionTargets(ids: ids)
    }

    func transcriptionTargets(clipIds: [String]) -> [Clip] {
        agentProjectState.transcriptionTargets(clipIds: clipIds)
    }

    func captionTargets(trackIds: Set<String>) -> [Clip] {
        agentProjectState.captionTargets(trackIds: trackIds)
    }

    private struct CaptionTarget: Sendable {
        let id: String
        let trackId: String
        let clip: Clip
    }

    private struct PreparedTranscript: Sendable {
        let timelineId: String
        let timeline: Timeline
        let targets: [CaptionTarget]
        let results: [String: TranscriptionResult]
    }

    @discardableResult
    func generateCaptions(for request: CaptionRequest) async throws -> [String] {
        let prepared = try await prepareTranscript(for: request)
        let preparationTimeline = prepared.timeline
        let input = CaptionSpecBuilder.Input(
            targets: prepared.targets.compactMap { target in
                prepared.results[target.clip.mediaRef].map { CaptionSpecBuilder.Target(clip: target.clip, result: $0) }
            },
            fps: preparationTimeline.fps,
            timelineEndFrame: preparationTimeline.totalFrames,
            canvasWidth: preparationTimeline.width,
            canvasHeight: preparationTimeline.height,
            style: request.style,
            center: (Double(request.center.x), Double(request.center.y)),
            textCase: request.textCase.fontCase,
            maxWords: request.maxWords,
            maxCharacters: request.maxCharacters,
            gapSettings: request.gapSettings,
            animation: request.animation.isActive ? request.animation : nil
        )
        let specs = try await Self.captionSpecs(input)
        try Task.checkCancellation()
        guard captionPreparationIsCurrent(timelineId: prepared.timelineId, snapshot: preparationTimeline) else {
            throw CaptionError.timelineChanged
        }
        guard !specs.isEmpty else { return [] }
        return placeCaptionTrack(specs, actionName: "Generate Captions")
    }

    /// Builds caption specs off the main actor; it measures every candidate phrase.
    @concurrent
    static func captionSpecs(_ input: CaptionSpecBuilder.Input) async throws -> [TextClipSpec] {
        try CaptionSpecBuilder.build(input, measure: TextLayout.measure)
    }

    /// Places each subtitle asset's cues as one caption group on a new top track
    func placeCaptions(fromSubtitleAssets assets: [MediaAsset]) async {
        for asset in assets where asset.type == .subtitle {
            guard let url = mediaResolver.resolveURL(for: asset.id) else {
                mediaPanelToast = MediaPanelToast(message: L10n.string("Can't add captions — \"\(asset.name)\" is offline."))
                continue
            }
            do {
                try await importCaptions(from: url)
            } catch is CancellationError {
                return
            } catch {
                mediaPanelToast = MediaPanelToast(
                    message: L10n.string("Can't add captions from \"\(asset.name)\" — \(error.localizedDescription)")
                )
            }
        }
    }

    /// Parses a subtitle file into caption specs sized for the current timeline.
    func subtitleCaptionSpecs(from url: URL) async throws -> [TextClipSpec] {
        let preparationTimeline = timeline
        let cues = try await SubtitleFileParser.parseFile(at: url)
        return try await Self.subtitleCaptionSpecs(
            cues: cues, fps: preparationTimeline.fps,
            canvasWidth: preparationTimeline.width, canvasHeight: preparationTimeline.height
        )
    }

    @concurrent
    private static func subtitleCaptionSpecs(cues: [SubtitleCue], fps: Int, canvasWidth: Int, canvasHeight: Int) async throws -> [TextClipSpec] {
        try CaptionSpecBuilder.build(
            cues: cues, fps: fps, canvasWidth: canvasWidth, canvasHeight: canvasHeight,
            style: .caption, center: CaptionSpecBuilder.defaultCenter, measure: TextLayout.measure
        )
    }

    /// Imports an SRT or WebVTT file as one caption group on a new top track. One undo step.
    @discardableResult
    func importCaptions(from url: URL) async throws -> [String] {
        let owningTimelineId = activeTimelineId
        let preparationTimeline = timeline
        let specs = try await subtitleCaptionSpecs(from: url)
        try Task.checkCancellation()
        guard captionPreparationIsCurrent(timelineId: owningTimelineId, snapshot: preparationTimeline) else {
            throw CaptionError.timelineChanged
        }
        return placeCaptionTrack(specs, actionName: "Add Captions")
    }

    func timelineTranscript(
        for request: CaptionRequest
    ) async throws -> TimelineTranscriptDocument {
        let prepared = try await prepareTranscript(for: request)
        let document = await Self.makeTimelineTranscriptDocument(prepared)
        guard captionPreparationIsCurrent(
            timelineId: prepared.timelineId,
            snapshot: prepared.timeline
        ) else {
            throw CaptionError.timelineChanged
        }
        return document
    }

    func cachedTimelineTranscript() async -> TimelineTranscriptDocument? {
        let timelineId = activeTimelineId
        let snapshot = timeline
        var targets = resolvedCaptionTargets(for: CaptionRequest(autoDetect: true))
        guard !targets.isEmpty else { return nil }
        let clips = targets.map(\.clip)
        var results: [String: TranscriptionResult] = [:]
        var seen: Set<String> = []
        for target in targets where seen.insert(target.clip.mediaRef).inserted {
            guard !Task.isCancelled,
                  let url = mediaResolver.expectedURL(for: target.clip.mediaRef) else {
                return nil
            }
            let range = CaptionTranscriptMapper.sourceUnion(
                for: target.clip.mediaRef,
                clips: clips,
                fps: snapshot.fps
            )
            guard let cached = await TranscriptCache.shared.cachedTranscript(for: url, range: range) else {
                return nil
            }
            results[target.clip.mediaRef] = cached
        }
        guard !Task.isCancelled,
              activeTimelineId == timelineId,
              timeline == snapshot,
              let winner = CaptionTranscriptMapper.dominantSpeechTrackId(
                  targets.map { ($0.trackId, $0.clip) }, results: results, fps: snapshot.fps
              ) else {
            return nil
        }
        targets = targets.filter { $0.trackId == winner }
        return await Self.makeTimelineTranscriptDocument(PreparedTranscript(
            timelineId: timelineId,
            timeline: snapshot,
            targets: targets,
            results: results
        ))
    }

    @concurrent
    private static func makeTimelineTranscriptDocument(
        _ prepared: PreparedTranscript
    ) async -> TimelineTranscriptDocument {
        let rows = prepared.targets.flatMap { target -> [TimelineTranscriptRow] in
            guard let result = prepared.results[target.clip.mediaRef] else { return [] }
            let phrases = CaptionTranscriptMapper.phrases(
                for: target.clip,
                result: result,
                fps: prepared.timeline.fps,
                maxWords: nil,
                maxCharacters: nil,
                fits: { _ in true }
            )
            return CaptionBuilder.specs(
                for: phrases,
                sourceClip: target.clip,
                trackIndex: 0,
                fps: prepared.timeline.fps,
                style: .caption,
                captionGroupId: nil
            ).enumerated().map { index, spec in
                TimelineTranscriptRow(
                    id: "\(target.clip.id):\(index):\(spec.startFrame)",
                    clipId: target.clip.id,
                    text: spec.content,
                    startFrame: spec.startFrame,
                    endFrame: spec.startFrame + spec.durationFrames
                )
            }
        }
        .sorted { ($0.startFrame, $0.id) < ($1.startFrame, $1.id) }
        return TimelineTranscriptDocument(
            fps: prepared.timeline.fps,
            rows: rows,
            sourceTrackId: nil,
            sourceCaptionGroupId: nil
        )
    }

    private func prepareTranscript(
        for request: CaptionRequest
    ) async throws -> PreparedTranscript {
        let timelineId = activeTimelineId
        let timelineSnapshot = timeline
        var targets = resolvedCaptionTargets(for: request)
        guard !targets.isEmpty else { throw CaptionError.noSource }
        let results = try await captionTranscripts(
            for: targets.map(\.clip), censorProfanity: request.censorProfanity, locale: request.locale
        )
        try Task.checkCancellation()
        guard activeTimelineId == timelineId, timeline == timelineSnapshot else {
            throw CaptionError.timelineChanged
        }
        if request.autoDetect {
            targets = CaptionTranscriptMapper.dominantSpeechTrackId(
                targets.map { ($0.trackId, $0.clip) }, results: results, fps: timelineSnapshot.fps
            )
            .map { winner in targets.filter { $0.trackId == winner } } ?? []
        }
        return PreparedTranscript(
            timelineId: timelineId,
            timeline: timelineSnapshot,
            targets: targets,
            results: results
        )
    }

    private func resolvedCaptionTargets(for request: CaptionRequest) -> [CaptionTarget] {
        let candidates = request.autoDetect ? captionTargets(ids: []) : captionTargets(ids: request.sourceClipIds)
        return candidates.compactMap { c in
            findClip(id: c.id).map {
                CaptionTarget(id: c.id, trackId: timeline.tracks[$0.trackIndex].id, clip: timeline.tracks[$0.trackIndex].clips[$0.clipIndex])
            }
        }
    }

    func captionPreparationIsCurrent(
        timelineId: String,
        snapshot: Timeline
    ) -> Bool {
        activeTimelineId == timelineId && timeline == snapshot
    }

    private struct TranscribeJob {
        let mediaRef: String
        let url: URL
        let range: ClosedRange<Double>?
        let isVideo: Bool
    }

    /// Source transcripts by media id for the clips' audio, limited to the source spans they show.
    /// Profanity masking and a forced locale bypass the transcript cache. Throws only when every file fails.
    func captionTranscripts(
        for clips: [Clip],
        censorProfanity: Bool,
        locale: Locale?
    ) async throws -> [String: TranscriptionResult] {
        var seen: Set<String> = []
        let jobs: [TranscribeJob] = clips.compactMap { clip in
            guard seen.insert(clip.mediaRef).inserted else { return nil }
            guard let url = mediaResolver.resolveURL(for: clip.mediaRef) else { return nil }
            let range = CaptionTranscriptMapper.sourceUnion(for: clip.mediaRef, clips: clips, fps: timeline.fps)
            return TranscribeJob(mediaRef: clip.mediaRef, url: url, range: range, isVideo: captionUsesVideoAudioExtraction(for: clip))
        }

        let outcomes = await withTaskGroup(of: (String, Result<TranscriptionResult, Error>).self) { group in
            for job in jobs {
                group.addTask {
                    do {
                        let result: TranscriptionResult
                        if censorProfanity || locale != nil {
                            result = job.isVideo
                                ? try await Transcription.transcribeVideoAudio(videoURL: job.url, censorProfanity: censorProfanity, preferredLocale: locale, sourceRange: job.range)
                                : try await Transcription.transcribe(fileURL: job.url, censorProfanity: censorProfanity, preferredLocale: locale, sourceRange: job.range)
                        } else {
                            result = try await TranscriptCache.shared.transcript(for: job.url, isVideo: job.isVideo, range: job.range)
                        }
                        return (job.mediaRef, .success(result))
                    } catch {
                        return (job.mediaRef, .failure(error))
                    }
                }
            }
            var collected: [(String, Result<TranscriptionResult, Error>)] = []
            for await outcome in group { collected.append(outcome) }
            return collected
        }
        try Task.checkCancellation()

        var results: [String: TranscriptionResult] = [:]
        var firstError: Error?
        for (mediaRef, outcome) in outcomes {
            switch outcome {
            case .success(let result): results[mediaRef] = result
            case .failure(let error): firstError = firstError ?? error
            }
        }
        if results.isEmpty, let firstError { throw firstError }
        return results
    }

    /// Nested inside an open undo transaction this coalesces into the outer group.
    @discardableResult
    func placeCaptionTrack(_ specs: [TextClipSpec], actionName: String) -> [String] {
        undo.perform(actionName) {
            let before = timeline
            var next = before
            let ids = next.placeCaptionTrack(specs, measure: TextLayout.measure)
            guard !ids.isEmpty else { return [] }
            timeline = next
            registerTimelineSwap(undoState: before, redoState: next, actionName: actionName)
            notifyTimelineChanged(refreshVisuals: false)
            return ids
        }
    }
}
