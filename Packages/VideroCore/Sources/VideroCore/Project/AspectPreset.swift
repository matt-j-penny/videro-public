import Foundation

/// The canvas shapes offered for a timeline, at their standard resolutions.
public enum AspectPreset: CaseIterable, Sendable {
    case sixteenNine, nineByFourteen, nineSixteen, oneOne, fourThree, twoPointFourOne

    public var label: String {
        switch self {
        case .sixteenNine: "16:9"
        case .nineByFourteen: "9:14"
        case .nineSixteen: "9:16"
        case .oneOne: "1:1"
        case .fourThree: "4:3"
        case .twoPointFourOne: "2.4:1"
        }
    }

    public var width: Int {
        switch self {
        case .sixteenNine: 1920
        case .nineByFourteen: 1080
        case .nineSixteen: 1080
        case .oneOne: 1080
        case .fourThree: 1440
        case .twoPointFourOne: 2592
        }
    }

    public var height: Int {
        switch self {
        case .sixteenNine: 1080
        case .nineByFourteen: 1680
        case .nineSixteen: 1920
        case .oneOne: 1080
        case .fourThree: 1080
        case .twoPointFourOne: 1080
        }
    }

    public func matches(width: Int, height: Int) -> Bool {
        width == self.width && height == self.height
    }
}

extension TimelineSettings {
    /// The frame rates the project settings menu offers.
    public static let frameRatePresets = [24, 25, 30, 50, 60]
}
