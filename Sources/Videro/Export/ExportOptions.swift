import AVFoundation

extension ExportFormat {
    var utType: AVFileType? {
        switch self {
        case .h264, .h265: .mp4
        case .prores, .hevcHDR: .mov
        case .xml, .fcpxml: nil
        }
    }
}
