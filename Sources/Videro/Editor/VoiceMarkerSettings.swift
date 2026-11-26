import Foundation

/// User preferences for hold-to-dictate voice markers. Settings views bind to the same keys and defaults.
enum VoiceMarkerSettings {
    enum Key {
        static let microphoneID = "voiceMarkerMicrophoneID"
        static let colorHex = "voiceMarkerColor"
        static let resumesPlayback = "voiceMarkerResumesPlayback"
        static let keepsEditorOpen = "voiceMarkerKeepsEditorOpen"
        static let holdDelaySeconds = "voiceMarkerHoldDelay"
    }

    static let defaultColorHex = "#A666F2"
    static let defaultResumesPlayback = true
    static let defaultKeepsEditorOpen = true
    static let holdDelayOptions: [Double] = [0.2, 0.3, 0.5, 0.8]
    static let defaultHoldDelaySeconds = 0.3

    private static var defaults: UserDefaults { .standard }

    /// Nil records from the system default input.
    static var microphoneID: String? {
        defaults.string(forKey: Key.microphoneID).flatMap { $0.isEmpty ? nil : $0 }
    }

    static var color: TextStyle.RGBA {
        TextStyle.RGBA(hex: defaults.string(forKey: Key.colorHex) ?? defaultColorHex)
            ?? TextStyle.RGBA(hex: defaultColorHex)!
    }

    static var resumesPlayback: Bool {
        defaults.object(forKey: Key.resumesPlayback) as? Bool ?? defaultResumesPlayback
    }

    static var keepsEditorOpen: Bool {
        defaults.object(forKey: Key.keepsEditorOpen) as? Bool ?? defaultKeepsEditorOpen
    }

    static var holdDelay: Duration {
        let stored = defaults.double(forKey: Key.holdDelaySeconds)
        return .seconds(holdDelayOptions.contains(stored) ? stored : defaultHoldDelaySeconds)
    }
}
