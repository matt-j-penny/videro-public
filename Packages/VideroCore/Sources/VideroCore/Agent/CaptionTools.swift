import Foundation

/// A validated add_captions call, resolved before anything is transcribed.
public struct CaptionToolRequest {
    public enum Source: Equatable {
        case speech(TranscriptionScope)
        case subtitle(mediaRef: String)
    }

    public let source: Source
    public let style: TextStyle
    public let center: (x: Double, y: Double)
    public let animation: TextAnimation
    public let maxWords: Int?
    public let maxCharacters: Int?
    public let gapSettings: CaptionGapSettings
    public let censorProfanity: Bool
    /// The BCP-47 language the caller forced, if any.
    public let language: String?
    let transform: ParsedTextTransform?

    /// The clips to transcribe; nil for subtitle files.
    public var scope: TranscriptionScope? {
        if case .speech(let scope) = source { scope } else { nil }
    }
}

extension CaptionToolRequest {
    /// The Captions tab's request: its own style, center and limits, in the transcription's detected language.
    public init(
        scope: TranscriptionScope, style: TextStyle, center: (x: Double, y: Double), animation: TextAnimation,
        maxWords: Int?, maxCharacters: Int?, gapSettings: CaptionGapSettings
    ) {
        self.init(
            source: .speech(scope), style: style, center: center, animation: animation, maxWords: maxWords,
            maxCharacters: maxCharacters, gapSettings: gapSettings, censorProfanity: false, language: nil, transform: nil
        )
    }
}

/// add_captions: captions from transcripts the host provides, on their own track.
public enum CaptionTools {
    private static let allowedKeys: Set<String> = [
        "style", "transform", "censorProfanity", "language", "animation", "highlightColor", "maxWords",
        "maxCharacters", "trackIndex", "maximumGapSeconds", "subtitleMediaRef",
    ]

    public static func request(_ project: AgentProjectState, _ args: [String: Any]) throws -> CaptionToolRequest {
        try validateUnknownKeys(args, allowed: allowedKeys, path: "add_captions")

        if args.keys.contains("subtitleMediaRef") {
            guard let subtitleMediaRef = args.string("subtitleMediaRef"), !subtitleMediaRef.isEmpty else {
                throw ToolError("add_captions: subtitleMediaRef must be a non-empty media asset id string.")
            }
            let combined = Set(args.keys).subtracting(["subtitleMediaRef"])
            guard combined.isEmpty else {
                throw ToolError(
                    "add_captions: subtitleMediaRef uses the file's text, timing, and default styling as-is; "
                    + "remove \(combined.sorted().joined(separator: ", "))."
                )
            }
            return CaptionToolRequest(
                source: .subtitle(mediaRef: subtitleMediaRef), style: .caption, center: CaptionSpecBuilder.defaultCenter,
                animation: TextAnimation(), maxWords: nil, maxCharacters: nil, gapSettings: .default,
                censorProfanity: false, language: nil, transform: nil
            )
        }

        var style = TextStyle.caption
        if let stylePatch = try TextTools.parseTextStylePatch(args, path: "add_captions") {
            TextTools.applyTextStylePatch(stylePatch, to: &style)
        }
        let transform = try TextTools.parseTextTransform(args["transform"], path: "add_captions.transform")
        var center = CaptionSpecBuilder.defaultCenter
        if let x = transform?.x { center.x = x }
        if let y = transform?.y { center.y = y }
        let animation = try TextTools.parseTextAnimation(
            preset: args.string("animation"), highlightColor: args.string("highlightColor"), path: "add_captions"
        ) ?? TextAnimation()

        let maxWords = try limit("maxWords", from: args)
        let maxCharacters = try limit("maxCharacters", from: args)

        var gapSettings = CaptionGapSettings.default
        if let rawMaximumGap = args["maximumGapSeconds"] {
            guard !isJSONBoolean(rawMaximumGap),
                  rawMaximumGap is NSNumber || rawMaximumGap is Double || rawMaximumGap is Int,
                  let maximumGapSeconds = args.double("maximumGapSeconds"),
                  let parsed = CaptionGapSettings(maximumGapSeconds: maximumGapSeconds) else {
                throw ToolError(
                    "add_captions: maximumGapSeconds must be a finite number from "
                    + "\(CaptionGapSettings.maximumGapRange.lowerBound) through "
                    + "\(CaptionGapSettings.maximumGapRange.upperBound)."
                )
            }
            gapSettings = parsed
        }

        return CaptionToolRequest(
            source: .speech(try TranscriptTools.scope(project, args, path: "add_captions")),
            style: style,
            center: center,
            animation: animation,
            maxWords: maxWords,
            maxCharacters: maxCharacters,
            gapSettings: gapSettings,
            censorProfanity: args.bool("censorProfanity") ?? false,
            language: args.string("language"),
            transform: transform
        )
    }

    /// What the caption builder needs: each transcribed target clip, limited to the dominant speech track when the scope is automatic.
    public static func specInput(
        _ project: AgentProjectState,
        _ request: CaptionToolRequest,
        transcripts: TranscriptSet
    ) throws -> CaptionSpecBuilder.Input {
        let timeline = project.timeline
        guard let scope = request.scope else { throw ToolError("add_captions: subtitle files aren't transcribed.") }
        var targets: [(trackId: String, clip: Clip)] = scope.targets(in: project).compactMap { clip in
            timeline.location(ofClip: clip.id).map { (timeline.tracks[$0.trackIndex].id, clip) }
        }
        guard !targets.isEmpty else { throw ToolError("No audio clips to caption.") }
        if transcripts.results.isEmpty, let skipped = transcripts.skipped.first {
            throw ToolError("Couldn't transcribe \(skipped["file"] ?? "the audio"): \(skipped["reason"] ?? "unknown error")")
        }
        if scope == .automatic {
            let winner = CaptionTranscriptMapper.dominantSpeechTrackId(targets, results: transcripts.results, fps: timeline.fps)
            targets = targets.filter { $0.trackId == winner }
        }
        return CaptionSpecBuilder.Input(
            targets: targets.compactMap { target in
                transcripts.results[target.clip.mediaRef].map { CaptionSpecBuilder.Target(clip: target.clip, result: $0) }
            },
            fps: timeline.fps,
            timelineEndFrame: timeline.totalFrames,
            canvasWidth: timeline.width,
            canvasHeight: timeline.height,
            style: request.style,
            center: request.center,
            textCase: .mixed,
            maxWords: request.maxWords,
            maxCharacters: request.maxCharacters,
            gapSettings: request.gapSettings,
            animation: request.animation.isActive ? request.animation : nil
        )
    }

    /// Places built caption specs on a new top track and applies the request's horizontal anchor and rotations.
    public static func captionEdit(
        _ project: AgentProjectState,
        _ request: CaptionToolRequest,
        specs: [TextClipSpec],
        measure: TextMeasurer
    ) throws -> AgentEdit {
        var timeline = project.timeline
        let ids = try timeline.placeCaptionTrack(specs, measure: measure)
        guard !ids.isEmpty else { throw ToolError("No speech detected to caption.") }
        if let transform = request.transform {
            for id in ids {
                guard let loc = timeline.location(ofClip: id) else { continue }
                var clip = timeline.tracks[loc.trackIndex].clips[loc.clipIndex]
                if let x = transform.x {
                    clip.transform.centerX = request.style.alignment.centerX(anchorX: x, width: clip.transform.width)
                }
                if let rotation = transform.rotation { clip.transform.rotation = rotation }
                if let rotationX = transform.rotationX { clip.transform.rotationX = rotationX }
                if let rotationY = transform.rotationY { clip.transform.rotationY = rotationY }
                timeline.tracks[loc.trackIndex].clips[loc.clipIndex] = clip
            }
        }
        return AgentEdit(actionName: "Generate Captions (Agent)", timeline: timeline)
    }

    private static func limit(_ key: String, from args: [String: Any]) throws -> Int? {
        guard args.keys.contains(key) else { return nil }
        guard let value = exactJSONInt(args[key]), value >= 1 else {
            throw ToolError("add_captions: \(key) must be an integer >= 1.")
        }
        return value
    }
}
