import Foundation

public enum MatteAspect: String, CaseIterable, Identifiable, Sendable {
    case project = "Project", sixteenNine = "16:9", nineSixteen = "9:16"
    case oneOne = "1:1", fourThree = "4:3", nineFourteen = "9:14", twoPointFourOne = "2.4:1"
    public var id: String { rawValue }

    private var ratio: (Int, Int)? {
        switch self {
        case .project: nil
        case .sixteenNine: (16, 9)
        case .nineSixteen: (9, 16)
        case .oneOne: (1, 1)
        case .fourThree: (4, 3)
        case .nineFourteen: (9, 14)
        case .twoPointFourOne: (24, 10)
        }
    }

    public func pixelSize(timelineWidth w: Int, timelineHeight h: Int) -> (width: Int, height: Int) {
        guard let (aw, ah) = ratio else { return Matte.even(w, h) }
        return Matte.fit(short: min(w, h), aspectW: aw, aspectH: ah)
    }

    /// The media name a new matte gets.
    public func assetName(width: Int, height: Int) -> String {
        self == .project ? "Matte · \(width)×\(height)" : "Matte · \(rawValue)"
    }

    public static func parse(_ raw: String?) -> MatteAspect? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if raw.caseInsensitiveCompare("project") == .orderedSame { return .project }
        return MatteAspect(rawValue: raw)
    }
}

public enum Matte {
    public static func even(_ w: Int, _ h: Int) -> (width: Int, height: Int) {
        (max(2, (max(2, w) / 2) * 2), max(2, (max(2, h) / 2) * 2))
    }

    public static func fit(short edge: Int, aspectW: Int, aspectH: Int) -> (width: Int, height: Int) {
        let e = max(2, edge)
        let aw = Double(aspectW), ah = Double(aspectH)
        if aw >= ah { return even(Int((Double(e) * aw / ah).rounded()), e) }
        return even(e, Int((Double(e) * ah / aw).rounded()))
    }

    /// A unique file name for a new matte in the project's media folder.
    public static func filename() -> String {
        "matte-\(UUID().uuidString.prefix(8)).png"
    }
}
