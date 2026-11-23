import CoreGraphics

/// Pure per-frame evaluator for text animation
enum TextAnimator {
    struct ClipState: Equatable {
        var opacity: Float = 1
        var scale: CGFloat = 1
        /// Vertical offset as a fraction of render height (positive = down).
        var dy: CGFloat = 0
        static let identity = ClipState()
    }

    struct WordState: Equatable, Hashable {
        var opacity: Float = 1
        var scale: CGFloat = 1
        var dy: CGFloat = 0
        var color: TextStyle.RGBA
        var bgColor: TextStyle.RGBA?
    }

    /// Whole-clip entrance; identity unless the clip arrives as one piece.
    static func clipEntry(_ anim: TextAnimation, rel: Int) -> ClipState {
        guard anim.hasClipEntrance else { return .identity }
        let t = progress(rel, start: 0, dur: max(1, anim.perWordFrames))
        switch anim.effect {
        case .fade:
            return ClipState(opacity: Float(t))
        case .pop:
            return ClipState(opacity: Float(t), scale: 0.6 + 0.4 * CGFloat(t))
        case .rise:
            return ClipState(opacity: Float(t), dy: 0.05 * (1 - CGFloat(t)))
        case .none, .typewriter:
            return .identity
        }
    }

    /// Per-word state: the word's own look (`wordStyle`), then its arrival, then the spoken-word highlight.
    /// `base` is the clip's static text color.
    static func wordState(
        _ anim: TextAnimation?,
        word: WordTiming,
        nextWord: WordTiming?,
        rel: Int,
        base: TextStyle.RGBA,
        wordStyle: WordStyle? = nil
    ) -> WordState {
        var state = WordState(color: wordStyle?.color ?? base, bgColor: wordStyle?.background)
        if let opacity = wordStyle?.opacity { state.opacity = Float(min(1, max(0, opacity))) }
        guard let anim else { return state }

        let hand = max(1, anim.perWordFrames)
        if anim.delivery == .word {
            let t = progress(rel, start: word.startFrame, dur: hand)
            switch anim.effect {
            case .fade:
                state.opacity *= Float(t)
            case .pop:
                state.opacity *= Float(t)
                state.scale = 0.6 + 0.4 * CGFloat(t)
            case .rise:
                state.opacity *= Float(t)
                state.dy = 0.5 * (1 - CGFloat(t))
            case .none, .typewriter:
                break
            }
        }

        if let highlight = anim.highlight {
            let on = heldHighlightAmount(rel, word: word, nextWord: nextWord, ramp: min(hand, 4))
            switch anim.highlightStyle {
            case .text:
                state.color = lerp(state.color, highlight, CGFloat(on))
            case .block:
                var block = highlight
                block.a *= on
                if block.a > 0.001 { state.bgColor = block }
            }
        }
        return state
    }

    private static func heldHighlightAmount(
        _ rel: Int,
        word: WordTiming,
        nextWord: WordTiming?,
        ramp: Int
    ) -> Double {
        guard rel >= word.startFrame else { return 0 }
        let rampIn: Double
        if let duration = rampDuration(for: word, maximum: ramp) {
            let elapsed = rel.subtractingReportingOverflow(word.startFrame)
            guard !elapsed.overflow else { return 1 }
            rampIn = smoothstep(min(1, Double(elapsed.partialValue) / Double(duration)))
        } else {
            rampIn = 1
        }

        guard let nextWord, rel >= nextWord.startFrame else { return rampIn }
        guard let duration = rampDuration(for: nextWord, maximum: ramp) else { return 0 }
        let elapsed = rel.subtractingReportingOverflow(nextWord.startFrame)
        guard !elapsed.overflow else { return 0 }
        let rampOut = smoothstep(1 - min(1, Double(elapsed.partialValue) / Double(duration)))
        return min(rampIn, rampOut)
    }

    // MARK: - Helpers

    /// Eased 0→1 ramp across `dur` frames starting at `start`.
    private static func progress(_ rel: Int, start: Int, dur: Int) -> Double {
        smoothstep(linear(rel, start: start, dur: dur))
    }

    /// Raw (un-eased) 0→1 ramp across `dur` frames starting at `start`.
    private static func linear(_ rel: Int, start: Int, dur: Int) -> Double {
        guard rel > start else { return 0 }
        guard rel < start + dur else { return 1 }
        return Double(rel - start) / Double(dur)
    }

    private static func rampDuration(for word: WordTiming, maximum: Int) -> Int? {
        let span = word.endFrame.subtractingReportingOverflow(word.startFrame)
        guard !span.overflow, span.partialValue > 1 else { return nil }
        return min(max(1, maximum), max(1, span.partialValue / 2))
    }

    private static func lerp(_ a: TextStyle.RGBA, _ b: TextStyle.RGBA, _ t: CGFloat) -> TextStyle.RGBA {
        let t = Double(min(1, max(0, t)))
        return TextStyle.RGBA(
            r: a.r + (b.r - a.r) * t,
            g: a.g + (b.g - a.g) * t,
            b: a.b + (b.b - a.b) * t,
            a: a.a + (b.a - a.a) * t
        )
    }
}
