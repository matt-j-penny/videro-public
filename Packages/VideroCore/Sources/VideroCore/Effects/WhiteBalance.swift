import Foundation

/// The temperature & tint correction as a 3×3 matrix on RGB values: the neutral's chromaticity from the
/// Robertson isotherm table (DNG SDK convention, tint along the isotherm), Bradford-adapted to 6500 K.
public enum WhiteBalance {
    public static let targetTemperature = 6500.0

    /// Row-major; `out = M · rgb`.
    public static func matrix(temperature: Double, tint: Double) -> [Double] {
        let toXYZ = [0.4124564, 0.3575761, 0.1804375, 0.2126729, 0.7151522, 0.0721750, 0.0193339, 0.1191920, 0.9503041]
        let bradford = [0.8951, 0.2664, -0.1614, -0.7502, 1.7135, 0.0367, 0.0389, -0.0685, 1.0296]
        let source = multiply(bradford, xyz(chromaticity(temperature: temperature, tint: tint)))
        let target = multiply(bradford, xyz(chromaticity(temperature: targetTemperature, tint: 0)))
        let scale = [target[0] / source[0], 0, 0, 0, target[1] / source[1], 0, 0, 0, target[2] / source[2]]
        return multiply(inverse(toXYZ), multiply(inverse(bradford), multiply(scale, multiply(bradford, toXYZ))))
    }

    private static let isotherms: [(r: Double, u: Double, v: Double, t: Double)] = [
        (0, 0.18006, 0.26352, -0.24341), (10, 0.18066, 0.26589, -0.25479), (20, 0.18133, 0.26846, -0.26876),
        (30, 0.18208, 0.27119, -0.28539), (40, 0.18293, 0.27407, -0.30470), (50, 0.18388, 0.27709, -0.32675),
        (60, 0.18494, 0.28021, -0.35156), (70, 0.18611, 0.28342, -0.37915), (80, 0.18740, 0.28668, -0.40955),
        (90, 0.18880, 0.28997, -0.44278), (100, 0.19032, 0.29326, -0.47888), (125, 0.19462, 0.30141, -0.58204),
        (150, 0.19962, 0.30921, -0.70471), (175, 0.20525, 0.31647, -0.84901), (200, 0.21142, 0.32312, -1.0182),
        (225, 0.21807, 0.32909, -1.2168), (250, 0.22511, 0.33439, -1.4512), (275, 0.23247, 0.33904, -1.7298),
        (300, 0.24010, 0.34308, -2.0637), (325, 0.24702, 0.34655, -2.4681), (350, 0.25591, 0.34951, -2.9641),
        (375, 0.26400, 0.35200, -3.5814), (400, 0.27218, 0.35407, -4.3633), (425, 0.28039, 0.35577, -5.3762),
        (450, 0.28863, 0.35714, -6.7262), (475, 0.29685, 0.35823, -8.5955), (500, 0.30505, 0.35907, -11.324),
        (525, 0.31320, 0.35968, -15.628), (550, 0.32129, 0.36011, -23.325), (575, 0.32931, 0.36038, -40.770),
        (600, 0.33724, 0.36051, -116.45),
    ]

    static func chromaticity(temperature: Double, tint: Double) -> (x: Double, y: Double) {
        let r = 1e6 / max(1, temperature)
        let offset = tint / -3000
        var i = 0
        while i < isotherms.count - 2, r >= isotherms[i + 1].r { i += 1 }
        let a = isotherms[i], b = isotherms[i + 1]
        let f = (b.r - r) / (b.r - a.r)
        var u = a.u * f + b.u * (1 - f)
        var v = a.v * f + b.v * (1 - f)
        let la = (1 + a.t * a.t).squareRoot(), lb = (1 + b.t * b.t).squareRoot()
        var du = f / la + (1 - f) / lb
        var dv = a.t / la * f + b.t / lb * (1 - f)
        let length = (du * du + dv * dv).squareRoot()
        du /= length; dv /= length
        u += du * offset
        v += dv * offset
        return (1.5 * u / (u - 4 * v + 2), v / (u - 4 * v + 2))
    }

    private static func xyz(_ c: (x: Double, y: Double)) -> [Double] { [c.x / c.y, 1, (1 - c.x - c.y) / c.y] }

    private static func multiply(_ a: [Double], _ b: [Double]) -> [Double] {
        if b.count == 3 { return (0..<3).map { i in (0..<3).reduce(0) { $0 + a[i * 3 + $1] * b[$1] } } }
        return (0..<9).map { k in (0..<3).reduce(0) { $0 + a[(k / 3) * 3 + $1] * b[$1 * 3 + k % 3] } }
    }

    private static func inverse(_ m: [Double]) -> [Double] {
        let (a, b, c, d, e, f, g, h, i) = (m[0], m[1], m[2], m[3], m[4], m[5], m[6], m[7], m[8])
        let A = e * i - f * h, B = f * g - d * i, C = d * h - e * g
        let det = a * A + b * B + c * C
        return [A, c * h - b * i, b * f - c * e, B, a * i - c * g, c * d - a * f, C, b * g - a * h, a * e - b * d].map { $0 / det }
    }
}
