public enum ClipType: String, Codable, Sendable, CaseIterable {
    case video
    case audio
    case image
    case text
    case shape
    case lottie
    /// A HyperFrames HTML motion template, rendered to a transparent video.
    case template
    case sequence
    case subtitle

    public var trackLabel: String {
        switch self {
        case .video: "Video"
        case .audio: "Audio"
        case .image: "Image"
        case .text: "Text"
        case .shape: "Shape"
        case .lottie: "Lottie"
        case .template: "Template"
        case .sequence: "Video"
        case .subtitle: "Subtitle"
        }
    }

    public var trackLabelPrefix: String { String(trackLabel.prefix(1)) }

    public var isVisual: Bool {
        self != .audio && self != .subtitle
    }

    /// Drawn by the compositor from the clip itself; there is no source media.
    public var isGenerated: Bool { self == .text || self == .shape }

    public func isCompatible(with other: ClipType) -> Bool {
        self == other || (self.isVisual && other.isVisual)
    }

    public init?(fileExtension ext: String) {
        switch ext {
        case "mov", "mp4", "m4v": self = .video
        case "mp3", "wav", "aac", "m4a", "aiff", "aif", "aifc", "caf", "flac": self = .audio
        case "png", "jpg", "jpeg", "tiff", "heic", "webp": self = .image
        case "json", "lottie": self = .lottie
        case "html", "htm": self = .template
        case "srt", "vtt": self = .subtitle
        default: return nil
        }
    }
}
