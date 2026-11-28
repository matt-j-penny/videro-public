import Foundation

public enum Defaults {
    public static let pixelsPerFrame: Double = 4.0
    public static let imageDurationSeconds: Double = 5.0
    public static let audioTTSDurationSeconds: Double = 10.0
    public static let audioMusicDurationSeconds: Double = 60.0
    public static let textDurationSeconds: Double = 3.0
    public static let aspectTolerance: Double = 0.02
}

public enum TrackSize {
    public static let defaultHeight: CGFloat = 44
    public static let minHeight: CGFloat = 32
    public static let maxHeight: CGFloat = 200
}
