import Foundation

public enum DialogueLoudness {
    /// A frame at or below this level is quiet: a quarter of the way from the noise floor to loud speech.
    public static func quietThreshold(_ levels: [Float]) -> Float? {
        let sorted = levels.sorted()
        guard let floor = sorted.first, let peak = sorted.last, peak > floor else { return nil }
        let noise = sorted[sorted.count / 50]
        let loud = sorted[sorted.count * 95 / 100]
        return noise + (loud - noise) * 0.25
    }
}
