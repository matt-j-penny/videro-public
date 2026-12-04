import Foundation

/// How someone likes their videos edited. The AI agent reads the profile it is asked to edit with.
public struct EditingProfile: Codable, Sendable, Equatable, Identifiable {
    /// Where the profile the agent follows by default is remembered.
    public static let activeIDKey = "editingProfiles.activeID"
    /// The folder, beside the profiles, that keeps copies of the user's sound effect files.
    public static let soundEffectsDirectoryName = "SoundEffects"

    public var id: String = UUID().uuidString
    public var name: String
    /// Plain-language rules the agent always follows, one per line.
    public var rules: [String] = []
    public var brand = Brand()
    public var cutting = Cutting()
    /// Motion templates the user wants used, and when.
    public var templates: [TemplateNote] = []
    /// The user's own sound effect files, and when to use each.
    public var soundEffects: [SoundEffect] = []
    public var transitions = Transitions()
    /// Free-form notes the agent follows for each kind of decision.
    public var captions = String()
    public var motionGraphics = String()
    public var musicAndAudio = String()
    public var brollAndLayouts = String()

    public init(name: String) {
        self.name = name
    }

    /// Colours as "#RRGGBB" and font family names; nil leaves the tool's own default.
    public struct Brand: Codable, Sendable, Equatable {
        public var primaryColor: String?
        public var accentColor: String?
        public var textColor: String?
        public var backgroundColor: String?
        public var headingFont: String?
        public var bodyFont: String?

        public init(
            primaryColor: String? = nil, accentColor: String? = nil, textColor: String? = nil,
            backgroundColor: String? = nil, headingFont: String? = nil, bodyFont: String? = nil
        ) {
            self.primaryColor = primaryColor
            self.accentColor = accentColor
            self.textColor = textColor
            self.backgroundColor = backgroundColor
            self.headingFont = headingFont
            self.bodyFont = bodyFont
        }
    }

    public struct Cutting: Codable, Sendable, Equatable {
        public var handles = CutHandles.default
        public var minimumPauseSeconds = SilenceRemovalSettings.default.minimumPauseSeconds
        public var fillerWords = ["um", "uh", "erm", "ah"]

        public init() {}

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let defaults = Cutting()
            let before = try c.decodeIfPresent(Int.self, forKey: .handleBeforeFrames).flatMap { CutHandles.range.contains($0) ? $0 : nil }
            let after = try c.decodeIfPresent(Int.self, forKey: .handleAfterFrames).flatMap { CutHandles.range.contains($0) ? $0 : nil }
            handles = CutHandles(before: before ?? defaults.handles.before, after: after ?? defaults.handles.after)
            minimumPauseSeconds = try c.decodeIfPresent(Double.self, forKey: .minimumPauseSeconds)
                .flatMap { SilenceRemovalSettings.minimumPauseRange.contains($0) ? $0 : nil } ?? defaults.minimumPauseSeconds
            fillerWords = try c.decodeIfPresent([String].self, forKey: .fillerWords) ?? defaults.fillerWords
        }

        public func encode(to encoder: Encoder) throws {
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
    public struct TemplateNote: Codable, Sendable, Equatable, Identifiable {
        public var templateID: String
        /// Shown when the template is no longer in the library.
        public var name: String
        public var whenToUse = String()

        public var id: String { templateID }

        public init(templateID: String, name: String, whenToUse: String = String()) {
            self.templateID = templateID
            self.name = name
            self.whenToUse = whenToUse
        }
    }

    /// A copy of an audio file the user added, kept in the store's sound effects folder.
    public struct SoundEffect: Codable, Sendable, Equatable, Identifiable {
        public var id: String = UUID().uuidString
        public var fileName: String
        public var name: String
        public var whenToUse = String()

        public init(id: String = UUID().uuidString, fileName: String, name: String, whenToUse: String = String()) {
            self.id = id
            self.fileName = fileName
            self.name = name
            self.whenToUse = whenToUse
        }

        /// The copy's file name: the effect's id with the source's extension.
        public static func copy(of sourceFileName: String) -> SoundEffect {
            let url = URL(fileURLWithPath: sourceFileName)
            var effect = SoundEffect(fileName: "", name: url.deletingPathExtension().lastPathComponent)
            effect.fileName = url.pathExtension.isEmpty ? effect.id : "\(effect.id).\(url.pathExtension.lowercased())"
            return effect
        }
    }

    public struct Transitions: Codable, Sendable, Equatable {
        /// Free-form notes on how to move between shots and sections.
        public var notes = String()
        public var templates: [TemplateNote] = []

        public init() {}
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, rules, brand, cutting, templates, soundEffects, transitions
        case captions, motionGraphics, musicAndAudio, brollAndLayouts
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        rules = try c.decodeIfPresent([String].self, forKey: .rules) ?? []
        brand = try c.decodeIfPresent(Brand.self, forKey: .brand) ?? Brand()
        cutting = try c.decodeIfPresent(Cutting.self, forKey: .cutting) ?? Cutting()
        templates = try c.decodeIfPresent([TemplateNote].self, forKey: .templates) ?? []
        soundEffects = try c.decodeIfPresent([SoundEffect].self, forKey: .soundEffects) ?? []
        transitions = try c.decodeIfPresent(Transitions.self, forKey: .transitions) ?? Transitions()
        captions = try c.decodeIfPresent(String.self, forKey: .captions) ?? ""
        motionGraphics = try c.decodeIfPresent(String.self, forKey: .motionGraphics) ?? ""
        musicAndAudio = try c.decodeIfPresent(String.self, forKey: .musicAndAudio) ?? ""
        brollAndLayouts = try c.decodeIfPresent(String.self, forKey: .brollAndLayouts) ?? ""
    }

    /// A profile's file in the profiles folder.
    public static func fileName(id: String) -> String { "\(id).json" }

    public func encodedFile() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}

extension Array where Element == EditingProfile {
    /// Profiles from their files' contents, by name; unreadable files are skipped.
    public static func decodeProfiles(_ files: [Data]) -> [EditingProfile] {
        files.compactMap { try? JSONDecoder().decode(EditingProfile.self, from: $0) }.sortedByName
    }

    public var sortedByName: [EditingProfile] {
        sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// `name`, or `name 2`, `name 3`… when another profile already has it, ignoring case.
    public func uniqueName(_ name: String, excluding id: String) -> String {
        let taken = Set(filter { $0.id != id }.map { $0.name.lowercased() })
        guard taken.contains(name.lowercased()) else { return name }
        var suffix = 2
        while taken.contains("\(name) \(suffix)".lowercased()) { suffix += 1 }
        return "\(name) \(suffix)"
    }

    /// The edited profile as it is saved: same id, a trimmed name that falls back to the old one; nil when nothing changed.
    public func normalizedUpdate(_ edited: EditingProfile) -> EditingProfile? {
        guard let current = first(where: { $0.id == edited.id }) else { return nil }
        var profile = edited
        profile.name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if profile.name.isEmpty { profile.name = current.name }
        return profile == current ? nil : profile
    }

    /// A copy of the profile under a new id and a unique "… Copy" name.
    public func duplicate(_ id: String) -> EditingProfile? {
        guard var copy = first(where: { $0.id == id }) else { return nil }
        copy.id = UUID().uuidString
        copy.name = uniqueName(copy.name + " Copy", excluding: copy.id)
        return copy
    }

    /// Finds a profile by id, or by name ignoring case.
    public func profile(matching reference: String) -> EditingProfile? {
        first { $0.id == reference }
            ?? first { $0.name.caseInsensitiveCompare(reference) == .orderedSame }
    }
}

extension EditingProfile.Brand {
    public var agentObject: [String: String] {
        [
            "primaryColor": primaryColor, "accentColor": accentColor, "textColor": textColor,
            "backgroundColor": backgroundColor, "headingFont": headingFont, "bodyFont": bodyFont,
        ].compactMapValues { $0 }
    }

    /// Fills this brand's font, text colour and highlight into a text-tool call wherever the call leaves them unset.
    public func filling(_ args: [String: Any], font: String?) -> [String: Any] {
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
    public var silenceRemovalSettings: SilenceRemovalSettings? {
        SilenceRemovalSettings(
            minimumPauseSeconds: minimumPauseSeconds,
            speechPaddingSeconds: SilenceRemovalSettings.default.speechPaddingSeconds
        )
    }
}
