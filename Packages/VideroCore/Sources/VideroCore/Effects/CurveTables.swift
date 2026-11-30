import Foundation

public enum CurveTables {
    public static let width = 256
}

extension GradeCurve {
    /// RGBA float rows sampled by the curve kernel: per-channel curves (R, G, B) and the master curve in every channel.
    public func lookupTables(width w: Int = CurveTables.width) -> (channels: [Float], master: [Float]) {
        var ch = [Float](repeating: 0, count: w * 4)
        var ms = [Float](repeating: 0, count: w * 4)
        func cl(_ v: Double) -> Float { Float(min(1, max(0, v))) }
        for x in 0..<w {
            let t = Double(x) / Double(w - 1)
            ch[x * 4] = cl(Self.eval(red, t))
            ch[x * 4 + 1] = cl(Self.eval(green, t))
            ch[x * 4 + 2] = cl(Self.eval(blue, t))
            ch[x * 4 + 3] = 1
            let m = cl(Self.eval(master, t))
            ms[x * 4] = m; ms[x * 4 + 1] = m; ms[x * 4 + 2] = m; ms[x * 4 + 3] = 1
        }
        return (ch, ms)
    }
}

extension HueCurves {
    public static let maxHueShift = 1.0 / 12   // ±30° at a full push
    public static let maxLumShift = 0.5

    /// RGBA float row sampled at pixel hue: R = Δhue, G = saturation scale, B = Δluminance.
    public func lookupTable(width w: Int = CurveTables.width) -> [Float] {
        var px = [Float](repeating: 0, count: w * 4)
        for i in 0..<w {
            let hue = (Double(i) + 0.5) / Double(w)
            px[i * 4] = Float((Self.eval(hueVsHue, hue) - 0.5) * 2 * Self.maxHueShift)
            px[i * 4 + 1] = Float((Self.eval(hueVsSat, hue) - 0.5) * 2)
            px[i * 4 + 2] = Float((Self.eval(hueVsLum, hue) - 0.5) * 2 * Self.maxLumShift)
            px[i * 4 + 3] = 1
        }
        return px
    }
}
