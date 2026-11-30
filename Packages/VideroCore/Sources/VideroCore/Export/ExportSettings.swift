import Foundation

/// What an export writes: a rendered movie or a timeline interchange document.
public enum ExportFormat: Sendable {
    case h264, h265, prores, xml, fcpxml
    /// HEVC Main10, BT.2020 with HLG or PQ.
    case hevcHDR

    public var fileExtension: String {
        switch self {
        case .h264, .h265: "mp4"
        case .prores, .hevcHDR: "mov"
        case .xml: "xml"
        case .fcpxml: "fcpxml"
        }
    }

    public var isHDR: Bool { self == .hevcHDR }

    public var displayName: String {
        switch self {
        case .xml: "XML"
        case .fcpxml: "FCPXML"
        default: VideoCodec(exportFormat: self)?.rawValue ?? "Video"
        }
    }

    /// The HDR transfer the movie is encoded with: an HDR timeline delivers H.265 as HDR, and the
    /// dedicated HDR format follows the timeline, HLG by default. Everything else is Rec. 709.
    public func hdrTransfer(for colorSpace: OutputColorSpace) -> HDRTransfer? {
        switch self {
        case .hevcHDR: colorSpace.hdrTransfer ?? .hlg
        case .h265: colorSpace.hdrTransfer
        default: nil
        }
    }
}

public enum HDRTransfer: String, Sendable {
    case hlg, pq
}

extension OutputColorSpace {
    public var hdrTransfer: HDRTransfer? {
        switch self {
        case .rec709: nil
        case .rec2100HLG: .hlg
        case .rec2100PQ: .pq
        }
    }
}

public enum ExportResolution: String, CaseIterable, Identifiable, Sendable {
    case r720p = "720p"
    case r1080p = "1080p"
    case r1440p = "2K"
    case r4k = "4K"
    case matchTimeline = "Match Timeline"

    public var id: String { rawValue }

    public var title: String {
        self == .matchTimeline ? L10n.key("Match Timeline") : rawValue
    }

    public var shortSidePixels: Int? {
        switch self {
        case .r720p: 720
        case .r1080p: 1080
        case .r1440p: 1440
        case .r4k: 2160
        case .matchTimeline: nil
        }
    }

    /// The canvas scaled so its short side matches the preset, in even pixels.
    public func renderSize(for canvas: CGSize) -> CGSize {
        guard let shortSidePixels else { return evenSize(canvas) }
        let canvasShort = min(canvas.width, canvas.height)
        guard canvasShort > 0 else { return canvas }
        let scale = Double(shortSidePixels) / Double(canvasShort)
        return evenSize(CGSize(width: canvas.width * scale, height: canvas.height * scale))
    }

    private func evenSize(_ size: CGSize) -> CGSize {
        let w = (Int(size.width.rounded()) / 2) * 2
        let h = (Int(size.height.rounded()) / 2) * 2
        return CGSize(width: CGFloat(max(2, w)), height: CGFloat(max(2, h)))
    }
}

public enum VideoCodec: String, CaseIterable, Identifiable, Sendable {
    case h264 = "H.264"
    case h265 = "H.265"
    case prores = "ProRes"
    case hdr = "HEVC 10-bit HDR"

    public var id: String { rawValue }

    public var containerLabel: String {
        switch self {
        case .h264, .h265: "MPEG-4 (.mp4)"
        case .prores, .hdr: "QuickTime (.mov)"
        }
    }

    public var exportFormat: ExportFormat {
        switch self {
        case .h264: .h264
        case .h265: .h265
        case .prores: .prores
        case .hdr: .hevcHDR
        }
    }

    public init?(exportFormat: ExportFormat) {
        switch exportFormat {
        case .h264: self = .h264
        case .h265: self = .h265
        case .prores: self = .prores
        case .hevcHDR: self = .hdr
        case .xml, .fcpxml: return nil
        }
    }

    /// The export sheet's size estimate; bitrate scales with output pixel area.
    public func estimatedBytes(seconds: Double, renderSize: CGSize) -> Int64 {
        let megapixels = Double(renderSize.width * renderSize.height) / 1_000_000
        let bytesPerSecPerMP: Double = switch self {
        case .h264: 0.63e6
        case .h265: 0.32e6
        case .prores: 9.0e6
        case .hdr: 0.45e6
        }
        return Int64(bytesPerSecPerMP * max(0.1, megapixels) * seconds)
    }
}

/// The export sheet's destinations.
public enum ExportDestination: String, CaseIterable, Identifiable, Sendable {
    case video = "Video"
    case timeline = "Timeline"
    case videroProject = "Videro Project"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .video: L10n.key("Video")
        case .timeline: L10n.key("Timeline")
        case .videroProject: L10n.key("Videro Project")
        }
    }
}

/// Timeline interchange formats the export sheet offers.
public enum TimelineExportFormat: String, CaseIterable, Identifiable, Sendable {
    case xmeml = "XMEML"
    case fcpxml = "FCPXML"

    public var id: String { rawValue }

    public var exportFormat: ExportFormat {
        switch self {
        case .xmeml: .xml
        case .fcpxml: .fcpxml
        }
    }

    public var extensionLabel: String {
        switch self {
        case .xmeml: ".xml"
        case .fcpxml: ".fcpxml"
        }
    }

    /// FCPXML's version is picked separately.
    public var versionLabel: String {
        switch self {
        case .xmeml: "v4"
        case .fcpxml: ""
        }
    }

    public var summary: String {
        switch self {
        case .xmeml: L10n.key("Older interchange format, best when Premiere Pro is the destination. Supports basic edits and keyframes, but not text, color, effects, edge softness, or edge rounding.")
        case .fcpxml: L10n.key("Newer timeline format with better support for DaVinci Resolve and Final Cut Pro. Supports basic edits, keyframes, and text, but not color, effects, edge softness, or edge rounding.")
        }
    }

    public var compatibilityLabel: String {
        switch self {
        case .xmeml: "Premiere Pro and DaVinci Resolve"
        case .fcpxml: "DaVinci Resolve and Final Cut Pro"
        }
    }
}
