import Foundation

public enum AppAppearance: String, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    public static let defaultsKey = "appAppearance"
    public static let defaultValue = AppAppearance.dark

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .system: L10n.key("System")
        case .light: L10n.key("Light")
        case .dark: L10n.key("Dark")
        }
    }

    public static func stored(in defaults: UserDefaults) -> AppAppearance {
        defaults.string(forKey: defaultsKey).flatMap(AppAppearance.init(rawValue:)) ?? defaultValue
    }
}

public enum LayoutPreset: String, CaseIterable, Identifiable, Sendable {
    case `default`
    case media
    case vertical

    public static let defaultsKey = "layoutPreset"

    public var id: String { rawValue }

    /// Pressed with Command on the Mac and Control on Windows.
    public var shortcutKey: Character {
        switch self {
        case .default: "1"
        case .media: "2"
        case .vertical: "3"
        }
    }

    public var label: String {
        switch self {
        case .default: L10n.key("Default")
        case .media: L10n.key("Media")
        case .vertical: L10n.key("Vertical")
        }
    }

    public static func stored(in defaults: UserDefaults) -> LayoutPreset {
        defaults.string(forKey: defaultsKey).flatMap(LayoutPreset.init(rawValue:)) ?? .default
    }
}

/// The clip kinds whose timeline colour the user can change.
public enum TimelineClipColor: String, CaseIterable, Identifiable, Sendable {
    case video
    case audio
    case image
    case text
    case animation
    case sequence

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .video: L10n.key("Video")
        case .audio: L10n.key("Audio")
        case .image: L10n.key("Image")
        case .text: L10n.key("Text")
        case .animation: L10n.key("Animation")
        case .sequence: L10n.key("Sequence")
        }
    }

    public var defaultHex: String {
        switch self {
        case .video: "#7038DB"
        case .audio: "#2E7765"
        case .image: "#715486"
        case .text: "#715486"
        case .animation: "#A07822"
        case .sequence: "#B9B29A"
        }
    }

    public var defaultsKey: String { "timelineClipColor.\(rawValue)" }
}

/// User preferences for hold-to-dictate voice markers. Settings views bind to the same keys and defaults.
public enum VoiceMarkerSettings {
    public enum Key {
        public static let microphoneID = "voiceMarkerMicrophoneID"
        public static let colorHex = "voiceMarkerColor"
        public static let resumesPlayback = "voiceMarkerResumesPlayback"
        public static let keepsEditorOpen = "voiceMarkerKeepsEditorOpen"
        public static let holdDelaySeconds = "voiceMarkerHoldDelay"
    }

    public static let defaultColorHex = "#A666F2"
    public static let defaultResumesPlayback = true
    public static let defaultKeepsEditorOpen = true
    public static let holdDelayOptions: [Double] = [0.2, 0.3, 0.5, 0.8]
    public static let defaultHoldDelaySeconds = 0.3

    private static var defaults: UserDefaults { .standard }

    /// Nil records from the system default input.
    public static var microphoneID: String? {
        defaults.string(forKey: Key.microphoneID).flatMap { $0.isEmpty ? nil : $0 }
    }

    public static var color: TextStyle.RGBA {
        TextStyle.RGBA(hex: defaults.string(forKey: Key.colorHex) ?? defaultColorHex)
            ?? TextStyle.RGBA(hex: defaultColorHex)!
    }

    public static var resumesPlayback: Bool {
        defaults.object(forKey: Key.resumesPlayback) as? Bool ?? defaultResumesPlayback
    }

    public static var keepsEditorOpen: Bool {
        defaults.object(forKey: Key.keepsEditorOpen) as? Bool ?? defaultKeepsEditorOpen
    }

    public static var holdDelay: Duration {
        let stored = defaults.double(forKey: Key.holdDelaySeconds)
        return .seconds(holdDelayOptions.contains(stored) ? stored : defaultHoldDelaySeconds)
    }
}
