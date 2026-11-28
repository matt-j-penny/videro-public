import Foundation

/// The colour space a timeline is delivered in. Editing and preview are Rec. 709; an HDR setting
/// changes what H.265 exports are encoded and tagged as.
public enum OutputColorSpace: String, Codable, CaseIterable, Sendable {
    case rec709
    case rec2100HLG
    case rec2100PQ

    public var displayName: String {
        switch self {
        case .rec709: L10n.key("Rec. 709 (SDR)")
        case .rec2100HLG: L10n.key("Rec. 2100 HLG (HDR)")
        case .rec2100PQ: L10n.key("Rec. 2100 PQ (HDR)")
        }
    }
}
