import Foundation

/// How someone likes their videos edited. The AI agent reads the profile it is asked to edit with.
struct EditingProfile: Codable, Sendable, Equatable, Identifiable {
    var id: String = UUID().uuidString
    var name: String
    /// Plain-language rules the agent always follows, one per line.
    var rules: [String] = []
    var brand = Brand()
    var cutting = Cutting()
    /// Motion templates the user wants used, and when.
    var templates: [TemplateNote] = []
    /// The user's own sound effect files, and when to use each.
    var soundEffects: [SoundEffect] = []
    var transitions = Transitions()

    init(name: String) {
        self.name = name
    }

    /// Colours as "#RRGGBB" and font family names; nil leaves the tool's own default.
    struct Brand: Codable, Sendable, Equatable {
        var primaryColor: String?
        var accentColor: String?
        var textColor: String?
        var backgroundColor: String?
        var headingFont: String?
        var bodyFont: String?
    }

    struct Cutting: Codable, Sendable, Equatable {
        var handles = CutHandles.default
        var minimumPauseSeconds = SilenceRemovalSettings.default.minimumPauseSeconds
        var fillerWords = ["um", "uh", "erm", "ah"]

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let defaults = Cutting()
            let before = try c.decodeIfPresent(Int.self, forKey: .handleBeforeFrames).flatMap { CutHandles.range.contains($0) ? $0 : nil }
            let after = try c.decodeIfPresent(Int.self, forKey: .handleAfterFrames).flatMap { CutHandles.range.contains($0) ? $0 : nil }
            handles = CutHandles(before: before ?? defaults.handles.before, after: after ?? defaults.handles.after)
            minimumPauseSeconds = try c.decodeIfPresent(Double.self, forKey: .minimumPauseSeconds)
                .flatMap { SilenceRemovalSettings.minimumPauseRange.contains($0) ? $0 : nil } ?? defaults.minimumPauseSeconds
            fillerWords = try c.decodeIfPresent([String].self, forKey: .fillerWords) ?? defaults.fillerWords
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(handles.before, forKey: .handleBeforeFrames)
            try c.encode(handles.after, forKey: .handleAfterFrames)
            try c.encode(minimumPauseSeconds, forKey: .minimumPauseSeconds)
            try c.encode(fillerWords, forKey: .fillerWords)
        }

        private enum CodingKeys: String, CodingKey {
            case handleBeforeFrames, handleAfterFrames, minimumPauseSeconds, fillerWords
        }
    }

    /// A library template, linked by its catalog id, and when to use it.
    struct TemplateNote: Codable, Sendable, Equatable, Identifiable {
        var templateID: String
        /// Shown when the template is no longer in the library.
        var name: String
        var whenToUse = String()

        var id: String { templateID }
    }

    /// A copy of an audio file the user added, kept in the store's sound effects folder.
    struct SoundEffect: Codable, Sendable, Equatable, Identifiable {
        var id: String = UUID().uuidString
        var fileName: String
        var name: String
        var whenToUse = String()
    }

    struct Transitions: Codable, Sendable, Equatable {
        /// Free-form notes on how to move between shots and sections.
        var notes = String()
        var templates: [TemplateNote] = []
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, rules, brand, cutting, templates, soundEffects, transitions
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        rules = try c.decodeIfPresent([String].self, forKey: .rules) ?? []
        brand = try c.decodeIfPresent(Brand.self, forKey: .brand) ?? Brand()
        cutting = try c.decodeIfPresent(Cutting.self, forKey: .cutting) ?? Cutting()
        templates = try c.decodeIfPresent([TemplateNote].self, forKey: .templates) ?? []
        soundEffects = try c.decodeIfPresent([SoundEffect].self, forKey: .soundEffects) ?? []
        transitions = try c.decodeIfPresent(Transitions.self, forKey: .transitions) ?? Transitions()
    }
}

extension EditingProfile.Brand {
    var agentObject: [String: String] {
        [
            "primaryColor": primaryColor, "accentColor": accentColor, "textColor": textColor,
            "backgroundColor": backgroundColor, "headingFont": headingFont, "bodyFont": bodyFont,
        ].compactMapValues { $0 }
    }

    /// Fills this brand's font, text colour and highlight into a text-tool call wherever the call leaves them unset.
    func filling(_ args: [String: Any], font: String?) -> [String: Any] {
        guard args["style"] == nil || args["style"] is [String: Any] else { return args }
        var args = args
        var style = args["style"] as? [String: Any] ?? [:]
        if style["fontName"] == nil, let font { style["fontName"] = font }
        if style["color"] == nil, args["fillMode"] as? String != "footage", let textColor { style["color"] = textColor }
        if !style.isEmpty { args["style"] = style }
        if args["animation"] != nil, args["highlightColor"] == nil, let accentColor { args["highlightColor"] = accentColor }
        return args
    }
}

extension EditingProfile.Cutting {
    /// The editor's silence-removal controls start from this profile's minimum pause.
    var silenceRemovalSettings: SilenceRemovalSettings? {
        SilenceRemovalSettings(
            minimumPauseSeconds: minimumPauseSeconds,
            speechPaddingSeconds: SilenceRemovalSettings.default.speechPaddingSeconds
        )
    }
}
