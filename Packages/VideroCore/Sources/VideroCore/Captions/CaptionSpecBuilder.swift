import Foundation

/// A subtitle cue timed in timeline seconds, with markup already stripped.
public struct SubtitleCue: Equatable, Sendable {
    public var text: String
    public var startSeconds: Double
    public var endSeconds: Double

    public init(text: String, startSeconds: Double, endSeconds: Double) {
        self.text = text
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
    }
}

extension TextStyle {
    /// The default look of generated captions.
    public static var caption: TextStyle { TextStyle(fontSize: 48) }
}

/// Builds caption text clip specs from transcripts or subtitle cues: phrasing, sizing, placement and gap timing.
public enum CaptionSpecBuilder {
    /// Default caption center, in canvas fractions.
    public static let defaultCenter = (x: 0.5, y: 0.9)
    /// The widest a caption line grows before it breaks, as a fraction of canvas width.
    public static let maxTextWidthRatio = 0.9

    public struct Target: Sendable {
        public let clip: Clip
        public let result: TranscriptionResult

        public init(clip: Clip, result: TranscriptionResult) {
            self.clip = clip
            self.result = result
        }
    }

    public struct Input: Sendable {
        public let targets: [Target]
        public let fps: Int
        public let timelineEndFrame: Int
        public let canvasWidth: Int
        public let canvasHeight: Int
        public let style: TextStyle
        public let center: (x: Double, y: Double)
        public let textCase: TextStyle.FontCase
        public let maxWords: Int?
        public let maxCharacters: Int?
        public let gapSettings: CaptionGapSettings
        public let animation: TextAnimation?

        public init(
            targets: [Target],
            fps: Int,
            timelineEndFrame: Int,
            canvasWidth: Int,
            canvasHeight: Int,
            style: TextStyle,
            center: (x: Double, y: Double),
            textCase: TextStyle.FontCase,
            maxWords: Int?,
            maxCharacters: Int?,
            gapSettings: CaptionGapSettings,
            animation: TextAnimation?
        ) {
            self.targets = targets
            self.fps = fps
            self.timelineEndFrame = timelineEndFrame
            self.canvasWidth = canvasWidth
            self.canvasHeight = canvasHeight
            self.style = style
            self.center = center
            self.textCase = textCase
            self.maxWords = maxWords
            self.maxCharacters = maxCharacters
            self.gapSettings = gapSettings
            self.animation = animation
        }
    }

    /// Caption specs for track 0, one caption group. Measures every candidate phrase, so run it off the main actor.
    public static func build(_ input: Input, measure: TextMeasurer) throws -> [TextClipSpec] {
        try Task.checkCancellation()
        let groupId = UUID().uuidString
        var specs: [TextClipSpec] = []

        for target in input.targets {
            try Task.checkCancellation()
            let phrases = try CaptionTranscriptMapper.phrases(
                for: target.clip,
                result: target.result,
                fps: input.fps,
                maxWords: input.maxWords,
                maxCharacters: input.maxCharacters,
                fits: { text in
                    if Task.isCancelled { return true }
                    return try lineFits(text, style: input.style, canvasWidth: input.canvasWidth, canvasHeight: input.canvasHeight, measure: measure)
                }
            )
            try Task.checkCancellation()
            guard !phrases.isEmpty else { continue }

            let cased = phrases.map {
                CaptionBuilder.Phrase(text: input.textCase.apply(to: $0.text), start: $0.start, end: $0.end, words: $0.words)
            }
            specs.append(contentsOf: try CaptionBuilder.specs(
                for: cased,
                sourceClip: target.clip,
                trackIndex: 0,
                fps: input.fps,
                style: input.style,
                captionGroupId: groupId,
                animation: input.animation,
                transformFor: { text in
                    guard !Task.isCancelled else { return nil }
                    return try transform(
                        for: text, style: input.style, center: input.center,
                        canvasWidth: input.canvasWidth, canvasHeight: input.canvasHeight, measure: measure
                    )
                }
            ))
            try Task.checkCancellation()
        }
        return adjustedCaptionTiming(in: specs, settings: input.gapSettings, fps: input.fps, timelineEndFrame: input.timelineEndFrame)
    }

    /// Specs for imported subtitle cues. Honors the file's timing: overlaps are resolved but gaps are never closed.
    public static func build(
        cues: [SubtitleCue], fps: Int, canvasWidth: Int, canvasHeight: Int,
        style: TextStyle, center: (x: Double, y: Double), measure: TextMeasurer
    ) throws -> [TextClipSpec] {
        let groupId = UUID().uuidString
        var specs: [TextClipSpec] = []
        for cue in cues {
            try Task.checkCancellation()
            let startFrame = Int((cue.startSeconds * Double(fps)).rounded())
            let endFrame = Int((cue.endSeconds * Double(fps)).rounded())
            specs.append(TextClipSpec(
                trackIndex: 0,
                startFrame: startFrame,
                durationFrames: max(1, endFrame - startFrame),
                content: cue.text,
                style: style,
                transform: try transform(
                    for: cue.text, style: style, center: center,
                    canvasWidth: canvasWidth, canvasHeight: canvasHeight, measure: measure
                ),
                captionGroupId: groupId
            ))
        }
        // Zero-gap settings also make the trailing timeline-end hold a no-op.
        let honorFileTiming = CaptionGapSettings(maximumGapSeconds: 0) ?? .default
        return adjustedCaptionTiming(in: specs, settings: honorFileTiming, fps: fps, timelineEndFrame: 0)
    }

    private struct TimedCaption {
        var spec: TextClipSpec
        let originalDurationFrames: Int
    }

    private static func adjustedCaptionTiming(
        in specs: [TextClipSpec],
        settings: CaptionGapSettings,
        fps: Int,
        timelineEndFrame: Int
    ) -> [TextClipSpec] {
        let orderedIndices = specs.indices.sorted {
            let lhsStart = specs[$0].startFrame
            let rhsStart = specs[$1].startFrame
            return lhsStart == rhsStart ? $0 < $1 : lhsStart < rhsStart
        }
        var captions = orderedIndices.map {
            TimedCaption(spec: specs[$0], originalDurationFrames: specs[$0].durationFrames)
        }
        let maximumGapFrames = settings.maximumGapFrames(fps: fps)

        // Resolve collisions before extending captions across eligible gaps.
        for nextIndex in captions.indices.dropFirst() {
            let previousIndex = nextIndex - 1
            var previous = captions[previousIndex]
            var next = captions[nextIndex]
            resolveOverlap(previous: &previous, next: &next)
            captions[previousIndex] = previous
            captions[nextIndex] = next

            if maximumGapFrames > 0,
               let previousEnd = endFrame(of: captions[previousIndex].spec),
               let gap = positiveDistance(from: previousEnd, to: captions[nextIndex].spec.startFrame),
               gap <= maximumGapFrames,
               let duration = positiveDistance(
                   from: captions[previousIndex].spec.startFrame,
                   to: captions[nextIndex].spec.startFrame
               ) {
                captions[previousIndex].spec = resized(captions[previousIndex].spec, durationFrames: duration)
            }
        }

        if maximumGapFrames > 0,
           let lastIndex = captions.indices.last,
           let currentEnd = endFrame(of: captions[lastIndex].spec) {
            let available = timelineEndFrame.subtractingReportingOverflow(currentEnd)
            if !available.overflow {
                let holdFrames = min(maximumGapFrames, max(0, available.partialValue))
                let duration = captions[lastIndex].spec.durationFrames.addingReportingOverflow(holdFrames)
                if holdFrames > 0, !duration.overflow {
                    captions[lastIndex].spec = resized(captions[lastIndex].spec, durationFrames: duration.partialValue)
                }
            }
        }
        return captions.map(\.spec)
    }

    private static func resolveOverlap(previous: inout TimedCaption, next: inout TimedCaption) {
        guard let previousEnd = endFrame(of: previous.spec),
              next.spec.startFrame < previousEnd else { return }

        if next.spec.startFrame <= previous.spec.startFrame {
            // Preserve transcript order when starts quantize to the same frame.
            previous.spec = resized(previous.spec, durationFrames: 1)
            if let shiftedStart = endFrame(of: previous.spec) {
                shiftStartPreservingEnd(&next.spec, to: shiftedStart)
            }
            return
        }

        let overlap = positiveDistance(from: next.spec.startFrame, to: previousEnd)
        if overlap == 1, previous.originalDurationFrames < next.originalDurationFrames {
            // The shorter caption owns a one-frame rounding collision.
            shiftStartPreservingEnd(&next.spec, to: previousEnd)
            return
        }

        // Wider overlaps end at the next caption's authoritative start.
        if let duration = positiveDistance(from: previous.spec.startFrame, to: next.spec.startFrame) {
            previous.spec = resized(previous.spec, durationFrames: duration)
        }
    }

    private static func endFrame(of spec: TextClipSpec) -> Int? {
        let result = spec.startFrame.addingReportingOverflow(spec.durationFrames)
        return result.overflow ? nil : result.partialValue
    }

    private static func positiveDistance(from start: Int, to end: Int) -> Int? {
        let result = end.subtractingReportingOverflow(start)
        return !result.overflow && result.partialValue > 0 ? result.partialValue : nil
    }

    private static func shiftStartPreservingEnd(_ spec: inout TextClipSpec, to startFrame: Int) {
        let wordOffsetFrames = positiveDistance(from: spec.startFrame, to: startFrame) ?? 0
        let originalEnd = endFrame(of: spec)
        spec.startFrame = startFrame
        let durationFrames = originalEnd.flatMap { positiveDistance(from: startFrame, to: $0) } ?? 1
        spec = resized(spec, durationFrames: durationFrames, wordOffsetFrames: wordOffsetFrames)
    }

    private static func resized(_ spec: TextClipSpec, durationFrames: Int, wordOffsetFrames: Int = 0) -> TextClipSpec {
        var resized = spec
        resized.durationFrames = durationFrames
        guard let originalWords = resized.words else { return resized }

        let words = originalWords.compactMap { word -> WordTiming? in
            let shiftedStart = word.startFrame.subtractingReportingOverflow(wordOffsetFrames)
            let shiftedEnd = word.endFrame.subtractingReportingOverflow(wordOffsetFrames)
            let start = min(max(0, shiftedStart.overflow ? 0 : shiftedStart.partialValue), durationFrames)
            let end = min(max(start, shiftedEnd.overflow ? 0 : shiftedEnd.partialValue), durationFrames)
            return end > start ? WordTiming(text: word.text, startFrame: start, endFrame: end) : nil
        }
        resized.words = words.isEmpty ? nil : words
        return resized
    }

    private static func lineFits(_ text: String, style: TextStyle, canvasWidth: Int, canvasHeight: Int, measure: TextMeasurer) throws -> Bool {
        let size = try TextLayout.naturalSize(content: text, style: style, maxWidth: nil, canvasHeight: Double(canvasHeight), measure: measure)
        return size.width <= Double(canvasWidth) * maxTextWidthRatio
    }

    private static func transform(
        for text: String,
        style: TextStyle,
        center: (x: Double, y: Double),
        canvasWidth: Int,
        canvasHeight: Int,
        measure: TextMeasurer
    ) throws -> Transform {
        let width = Double(canvasWidth)
        let height = Double(canvasHeight)
        let natural = try TextLayout.naturalSize(
            content: text, style: style, maxWidth: width * maxTextWidthRatio, canvasHeight: height, measure: measure
        )
        return Transform(center: center, width: natural.width / width, height: natural.height / height)
    }
}
