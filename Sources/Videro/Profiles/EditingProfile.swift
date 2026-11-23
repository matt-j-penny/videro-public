import Foundation

/// Any JSON value. Profiles keep the video manifest's own shape, so new manifest fields need no code here.
indirect enum JSONValue: Codable, Sendable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let value = try? c.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? c.decode(Double.self) {
            self = .number(value)
        } else if let value = try? c.decode(String.self) {
            self = .string(value)
        } else if let value = try? c.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try c.decode([String: JSONValue].self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let value): try c.encode(value)
        case .number(let value):
            // Whole numbers stay whole in the file: 14, not 14.0.
            if value.rounded() == value, abs(value) < 1e15 { try c.encode(Int(value)) } else { try c.encode(value) }
        case .string(let value): try c.encode(value)
        case .array(let value): try c.encode(value)
        case .object(let value): try c.encode(value)
        }
    }

    enum PathStep: Hashable, Sendable {
        case key(String)
        case index(Int)
    }

    subscript(path: [PathStep]) -> JSONValue? {
        guard let step = path.first else { return self }
        let rest = Array(path.dropFirst())
        switch (step, self) {
        case (.key(let key), .object(let object)): return object[key]?[rest]
        case (.index(let index), .array(let array)): return array.indices.contains(index) ? array[index][rest] : nil
        default: return nil
        }
    }

    /// Replaces the value at `path`; a path that doesn't exist is left alone.
    mutating func set(_ value: JSONValue, at path: [PathStep]) {
        guard let step = path.first else { self = value; return }
        let rest = Array(path.dropFirst())
        switch (step, self) {
        case (.key(let key), .object(var object)):
            guard var child = object[key] else { return }
            child.set(value, at: rest)
            object[key] = child
            self = .object(object)
        case (.index(let index), .array(var array)):
            guard array.indices.contains(index) else { return }
            array[index].set(value, at: rest)
            self = .array(array)
        default:
            return
        }
    }

    /// Plain Foundation objects, for JSONSerialization and tool results.
    var foundationObject: Any {
        switch self {
        case .null: NSNull()
        case .bool(let value): value
        case .number(let value): value.rounded() == value && abs(value) < 1e15 ? Int(value) : value
        case .string(let value): value
        case .array(let value): value.map(\.foundationObject)
        case .object(let value): value.mapValues(\.foundationObject)
        }
    }
}

/// How someone likes their videos edited: pacing, audio, captions, graphics and the rest, in the same
/// sections as a video manifest. The AI agent reads the profile it is asked to edit with.
struct EditingProfile: Codable, Sendable, Equatable, Identifiable {
    var id: String = UUID().uuidString
    var name: String
    /// The manifest's `base`: one entry per section (pacing, audio, captions, …).
    var sections: [String: JSONValue]
    /// The manifest's per-platform overrides (e.g. shorts), layered over `sections` for that platform.
    var variants: [String: JSONValue] = [:]

    /// Manifest section order; sections this list doesn't know follow alphabetically.
    static let sectionOrder = [
        "identity", "brand", "pacing", "audio", "music", "sfx", "transitions", "camera", "broll",
        "layouts", "structure", "captions", "motionGraphics", "repos", "color", "effects", "workflow",
    ]

    var orderedSectionKeys: [String] {
        let known = Self.sectionOrder.filter { sections[$0] != nil }
        return known + sections.keys.filter { !Self.sectionOrder.contains($0) }.sorted()
    }

    /// "cutsPerMin" → "Cuts per min", "broll" → "B-roll".
    static func label(for key: String) -> String {
        let special = ["broll": "B-roll", "sfx": "Sound effects", "motionGraphics": "Motion graphics", "repos": "Graphics toolkits"]
        if let label = special[key] { return label }
        var words = ""
        for character in key {
            if character == "_" { words += " "; continue }
            if character.isUppercase, !words.isEmpty, words.last != " " { words += " " }
            words.append(character)
        }
        let lowered = words.lowercased()
        return lowered.prefix(1).uppercased() + lowered.dropFirst()
    }

    /// Builds a profile from a video manifest (`manifest.json`): its `base` and `profiles`.
    init(manifest data: Data) throws {
        guard case .object(let root) = try JSONDecoder().decode(JSONValue.self, from: data),
              case .object(let base)? = root["base"], !base.isEmpty else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [
                NSLocalizedDescriptionKey: "This file isn't a video manifest: it has no \"base\" section.",
            ])
        }
        var name = "Imported Profile"
        if case .object(let meta)? = root["meta"], case .string(let metaName)? = meta["name"], !metaName.isEmpty {
            name = metaName
        }
        self.name = name
        sections = base
        if case .object(let profiles)? = root["profiles"] { variants = profiles }
    }

    init(name: String, sections: [String: JSONValue], variants: [String: JSONValue] = [:]) {
        self.name = name
        self.sections = sections
        self.variants = variants
    }

    /// A starting point with the common fields filled in with plain defaults.
    static func starter(name: String) -> EditingProfile {
        let sections = (try? JSONDecoder().decode([String: JSONValue].self, from: Data(starterJSON.utf8))) ?? [:]
        return EditingProfile(name: name, sections: sections)
    }

    private static let starterJSON = #"""
    {
      "identity": {
        "summary": "Describe the overall feel of your videos in a sentence or two.",
        "formats": ["long-form", "shorts"],
        "rules": ["One rule you never break"]
      },
      "pacing": {
        "cutsPerMin": 12,
        "maxStaticSec": 5,
        "silenceKeptMs": 150,
        "breaths": "cut",
        "retakes": "keep the last clean take",
        "jumpCuts": "hard jump cut",
        "letItBreathe": ["after a punchline"]
      },
      "audio": {
        "crossfadeFrames": 2,
        "roomTone": "fill gaps with room tone, never dead silence",
        "voiceChain": ["denoise", "normalise loudness"]
      },
      "music": {
        "moods": "light and upbeat",
        "underVoiceDb": -24,
        "ducking": true,
        "cutToBeat": "B-roll montages only"
      },
      "sfx": {
        "density": "light",
        "style": "clean and subtle",
        "never": ["cartoon sounds"]
      },
      "transitions": {
        "defaultCutPct": 95,
        "banned": ["star wipes"],
        "where": "section changes only, never mid-sentence"
      },
      "camera": {
        "angleSwitching": "switch angle on each new point",
        "maxDigitalZoom": 1.5,
        "verticalReframe": "track the face"
      },
      "broll": {
        "density": "every 8-12 seconds",
        "style": "literal first",
        "audio": "muted"
      },
      "layouts": {
        "pip": "speaker bottom-right over screen recordings",
        "switching": "full-frame speaker for opinions, screen for demos"
      },
      "structure": {
        "typicalSequence": ["hook", "context", "main points", "recap", "call to action"],
        "intro": "straight in, no branded sting",
        "outro": "short end card"
      },
      "captions": {
        "enabled": true,
        "style": "word-by-word with active word highlight",
        "maxWords": 3,
        "maxLines": 1,
        "animation": "pop",
        "numbers": "digits, not words"
      },
      "motionGraphics": {
        "style": "minimal, bold type, one idea per graphic",
        "maxOnScreen": 2,
        "never": ["over the speaker's face"]
      },
      "color": {
        "look": "clean, slightly warm",
        "skinPriority": true,
        "vignette": "none",
        "grain": "none"
      },
      "effects": {
        "speedRamps": "B-roll montages only",
        "shake": "never",
        "banned": ["glitch"]
      },
      "workflow": {
        "order": ["rough cut", "B-roll", "graphics", "captions", "music", "colour"],
        "decideAlone": ["trimming silences"],
        "mustAsk": ["removing a whole section"],
        "whenUnsure": "pick the simpler option and leave a marker on the timeline"
      }
    }
    """#
}
