extension ClipType {
    var sfSymbolName: String {
        switch self {
        case .video: "video"
        case .audio: "waveform"
        case .image: "photo"
        case .text: "textformat"
        case .lottie: "sparkles"
        case .template: "rectangle.stack.badge.play"
        case .sequence: "film.stack"
        case .subtitle: "captions.bubble"
        }
    }
}
