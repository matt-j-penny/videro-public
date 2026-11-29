import Foundation

extension TextStyle.Alignment {
    /// The x the agent addresses a text box by: its left edge, centre or right edge, following the alignment.
    public func anchorX(centerX: Double, width: Double) -> Double {
        switch self {
        case .left: centerX - width / 2
        case .center: centerX
        case .right: centerX + width / 2
        }
    }

    public func centerX(anchorX: Double, width: Double) -> Double {
        switch self {
        case .left: anchorX + width / 2
        case .center: anchorX
        case .right: anchorX - width / 2
        }
    }
}
