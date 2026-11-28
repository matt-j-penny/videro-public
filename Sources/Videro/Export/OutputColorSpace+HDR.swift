extension OutputColorSpace {
    var hdrTransfer: HDRVideoExporter.Transfer? {
        switch self {
        case .rec709: nil
        case .rec2100HLG: .hlg
        case .rec2100PQ: .pq
        }
    }
}
