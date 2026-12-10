import Foundation

public enum SourceFrameRate {
    /// Frames this much shorter than the average mark a variable-rate track, such as a screen recording that skips still frames.
    static let variableRateRatio = 2.0

    /// The track's constant frame rate, or nil when it has none: a variable-rate average says nothing about its motion.
    public static func constant(averageFPS: Double, shortestFrameSeconds: Double) -> Double? {
        guard averageFPS.isFinite, averageFPS > 0 else { return nil }
        guard shortestFrameSeconds.isFinite, shortestFrameSeconds > 0 else { return averageFPS }
        return 1 / shortestFrameSeconds > averageFPS * variableRateRatio ? nil : averageFPS
    }
}
