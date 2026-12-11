extension ClipShape.Kind {
    var sfSymbolName: String {
        switch self {
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .line: "line.diagonal"
        }
    }
}

extension ClipType {
    var sfSymbolName: String {
        switch self {
        case .video: "video"
        case .audio: "waveform"
        case .image: "photo"
        case .text: "textformat"
        case .shape: "square.on.circle"
        case .lottie: "sparkles"
        case .template: "rectangle.stack.badge.play"
        case .sequence: "film.stack"
        case .subtitle: "captions.bubble"
        }
    }
}
