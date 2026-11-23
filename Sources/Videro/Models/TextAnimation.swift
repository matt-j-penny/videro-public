import Foundation

struct WordTiming: Codable, Sendable, Equatable, Hashable {
    var text: String
    var startFrame: Int
    var endFrame: Int
}

/// Static look of one word, layered over the clip's text style. Keyed by word index on the clip.
struct WordStyle: Codable, Sendable, Equatable, Hashable {
    var color: TextStyle.RGBA?
    var background: TextStyle.RGBA?
    var opacity: Double?

    var isEmpty: Bool { color == nil && background == nil && opacity == nil }
}

extension Clip {
    /// Drops word styles whose word no longer exists after the text changed.
    mutating func pruneWordStyles() {
        guard let styles = wordStyles else { return }
        let count = TextFrameRenderer.wordTokens(in: (textStyle ?? TextStyle()).displayText(textContent ?? "")).count
        let kept = styles.filter { $0.key >= 0 && $0.key < count && !$0.value.isEmpty }
        wordStyles = kept.isEmpty ? nil : kept
    }
}

/// How text arrives (`effect`), what it arrives as (`delivery`), and whether the spoken word lights up (`highlight`).
struct TextAnimation: Codable, Sendable, Equatable {
    enum Effect: String, Codable, CaseIterable, Sendable {
        case none, fade, pop, rise, typewriter

        var displayName: String {
            switch self {
            case .none: L10n.key("Off")
            case .fade: L10n.key("Fade")
            case .pop: L10n.key("Pop")
            case .rise: L10n.key("Rise")
            case .typewriter: L10n.key("Typewriter")
            }
        }
    }

    enum Delivery: String, Codable, CaseIterable, Sendable {
        case clip, word

        var displayName: String {
            switch self {
            case .clip: L10n.key("Whole Clip")
            case .word: L10n.key("Word by Word")
            }
        }
    }

    enum HighlightStyle: String, Codable, CaseIterable, Sendable {
        case text, block

        var displayName: String {
            switch self {
            case .text: L10n.key("Text")
            case .block: L10n.key("Block")
            }
        }
    }

    var effect: Effect = .none
    var delivery: Delivery = .clip
    /// Colour of the word being spoken; nil leaves words in the clip's colour.
    var highlight: TextStyle.RGBA?
    var highlightStyle: HighlightStyle = .text
    var perWordFrames: Int = 6

    var isActive: Bool { effect != .none || highlight != nil }

    /// Words move or light up one at a time, so the clip is drawn word by word.
    var isPerWord: Bool {
        effect != .typewriter && (highlight != nil || (delivery == .word && effect != .none))
    }

    /// The whole clip arrives as one piece.
    var hasClipEntrance: Bool { delivery == .clip && effect != .none && effect != .typewriter }

    static let defaultHighlight = TextStyle.RGBA(r: 1, g: 0.85, b: 0, a: 1)

    init(
        effect: Effect = .none,
        delivery: Delivery = .clip,
        highlight: TextStyle.RGBA? = nil,
        highlightStyle: HighlightStyle = .text,
        perWordFrames: Int = 6
    ) {
        self.effect = effect
        self.delivery = delivery
        self.highlight = highlight
        self.highlightStyle = highlightStyle
        self.perWordFrames = perWordFrames
    }

    // MARK: - Presets

    /// Named starting points for the gallery and the Agent; each is just an effect, delivery, and highlight.
    enum Preset: String, Codable, CaseIterable, Sendable {
        case none
        case fadeIn, popIn, slideUp, typewriter
        case wordReveal, wordPop, wordSlide, highlightPop, highlightBlock

        var displayName: String {
            switch self {
            case .none: L10n.key("Off")
            case .fadeIn: L10n.key("Fade In")
            case .popIn: L10n.key("Pop In")
            case .slideUp: L10n.key("Slide Up")
            case .typewriter: L10n.key("Typewriter")
            case .wordReveal: L10n.key("Word Reveal")
            case .wordPop: L10n.key("Word Pop")
            case .wordSlide: L10n.key("Word Slide")
            case .highlightPop: L10n.key("Highlight")
            case .highlightBlock: L10n.key("Highlight Block")
            }
        }

        var usesHighlight: Bool { self == .highlightPop || self == .highlightBlock }

        static let agentValues: [String] = ["off"] + allCases.filter { $0 != .none }.map(\.rawValue)

        static let perLine: [Preset] = [.fadeIn, .popIn, .slideUp, .typewriter]
        static let perWord: [Preset] = [.wordReveal, .wordPop, .wordSlide, .highlightPop, .highlightBlock]
    }

    init(preset: Preset, perWordFrames: Int = 6, highlight: TextStyle.RGBA? = nil) {
        self.init(perWordFrames: perWordFrames)
        self.highlight = highlight
        self.preset = preset
    }

    /// The preset this animation matches. Setting one replaces effect and delivery, and adds or drops
    /// the highlight as that preset needs; an existing highlight colour is kept.
    var preset: Preset {
        get {
            if highlight != nil, effect == .none {
                return highlightStyle == .block ? .highlightBlock : .highlightPop
            }
            switch (effect, delivery) {
            case (.none, _): return .none
            case (.typewriter, _): return .typewriter
            case (.fade, .clip): return .fadeIn
            case (.pop, .clip): return .popIn
            case (.rise, .clip): return .slideUp
            case (.fade, .word): return .wordReveal
            case (.pop, .word): return .wordPop
            case (.rise, .word): return .wordSlide
            }
        }
        set {
            // Whole-clip presets drop the highlight, word presets keep one that is already set,
            // and highlight presets make sure there is one.
            switch newValue {
            case .none: effect = .none; delivery = .clip; highlight = nil
            case .fadeIn: effect = .fade; delivery = .clip; highlight = nil
            case .popIn: effect = .pop; delivery = .clip; highlight = nil
            case .slideUp: effect = .rise; delivery = .clip; highlight = nil
            case .typewriter: effect = .typewriter; delivery = .clip; highlight = nil
            case .wordReveal: effect = .fade; delivery = .word
            case .wordPop: effect = .pop; delivery = .word
            case .wordSlide: effect = .rise; delivery = .word
            case .highlightPop, .highlightBlock:
                effect = .none
                delivery = .word
                highlight = highlight ?? Self.defaultHighlight
                highlightStyle = newValue == .highlightBlock ? .block : .text
            }
            if highlight == nil { highlightStyle = .text }
        }
    }

    // MARK: - Codable

    private enum CodingKeys: String, CodingKey {
        case effect, delivery, highlight, highlightStyle, perWordFrames, preset
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(perWordFrames: (try? c.decode(Int.self, forKey: .perWordFrames)) ?? 6)
        // `highlight` is a colour, or the string "none".
        highlight = try? c.decode(TextStyle.RGBA.self, forKey: .highlight)
        if let effect = try? c.decode(Effect.self, forKey: .effect) {
            self.effect = effect
            delivery = (try? c.decode(Delivery.self, forKey: .delivery)) ?? .clip
            highlightStyle = (try? c.decode(HighlightStyle.self, forKey: .highlightStyle)) ?? .text
        } else if let preset = try? c.decode(Preset.self, forKey: .preset) {
            // Projects saved before effect and delivery were separate settings.
            self.preset = preset
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(effect, forKey: .effect)
        try c.encode(delivery, forKey: .delivery)
        if let highlight {
            try c.encode(highlight, forKey: .highlight)
            try c.encode(highlightStyle, forKey: .highlightStyle)
        } else {
            try c.encode("none", forKey: .highlight)
        }
        try c.encode(perWordFrames, forKey: .perWordFrames)
    }
}
