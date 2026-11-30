import Foundation

/// Quantitative color measurements of a frame
public struct Scopes: Sendable, Equatable {
    public var lumaMean: Float
    public var lumaBlack: Float        // 2nd percentile
    public var lumaWhite: Float        // 98th percentile
    public var clipLow: Float          // fraction of pixels with luma < 0.02
    public var clipHigh: Float         // fraction with luma > 0.98
    public var lumaHistogram: [Float]  // 16 bins, normalized
    public var meanRGB: SIMD3<Float>
    public var blackRGB: SIMD3<Float>  // per-channel 2nd percentile
    public var whiteRGB: SIMD3<Float>  // per-channel 98th percentile
    public var shadowRGB: SIMD3<Float> // mean RGB of pixels with luma < 1/3
    public var midRGB: SIMD3<Float>
    public var highRGB: SIMD3<Float>   // mean RGB of pixels with luma > 2/3
    public var saturationMean: Float
    public var warmCoolBias: Float     // meanR − meanB  (+ = warm)
    public var greenMagentaBias: Float // meanG − (meanR+meanB)/2  (+ = green)
    public var hueHistogram: [Float]   // 12 bins of 30° from 0°/red, saturation-weighted, normalized
    public var colorfulPct: Float      // fraction of pixels with saturation > 0.15
}

public enum ColorScopes {
    /// Edge of the square grid a frame is resampled to before measuring.
    public static let gridEdge = 256

    /// Measures RGBA8 pixels (alpha ignored), usually a frame resampled to `gridEdge`².
    public static func measure(rgba bytes: [UInt8]) -> Scopes? {
        let count = bytes.count / 4
        guard count > 0 else { return nil }
        var rs = [Float](); rs.reserveCapacity(count)
        var gs = [Float](); gs.reserveCapacity(count)
        var bs = [Float](); bs.reserveCapacity(count)
        var ys = [Float](); ys.reserveCapacity(count)
        var sumR: Float = 0, sumG: Float = 0, sumB: Float = 0, sumY: Float = 0, sumSat: Float = 0
        var shadow = SIMD3<Float>.zero, mid = SIMD3<Float>.zero, high = SIMD3<Float>.zero
        var nShadow = 0, nMid = 0, nHigh = 0
        var clipLow = 0, clipHigh = 0
        var hist = [Float](repeating: 0, count: 16)
        var hueHist = [Float](repeating: 0, count: 12)
        var hueWeight: Float = 0, nColorful = 0

        for i in 0..<count {
            let r = Float(bytes[i * 4]) / 255, g = Float(bytes[i * 4 + 1]) / 255, b = Float(bytes[i * 4 + 2]) / 255
            let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
            rs.append(r); gs.append(g); bs.append(b); ys.append(y)
            sumR += r; sumG += g; sumB += b; sumY += y
            let mx = max(r, max(g, b)), mn = min(r, min(g, b))
            let sat: Float = mx > 0 ? (mx - mn) / mx : 0
            sumSat += sat
            if sat > 0.15 {
                nColorful += 1
                let d = mx - mn
                var h: Float = 0
                if d > 1e-6 {
                    if mx == r { h = (g - b) / d } else if mx == g { h = 2 + (b - r) / d } else { h = 4 + (r - g) / d }
                    h /= 6; if h < 0 { h += 1 }
                }
                hueHist[min(11, Int(h * 12))] += sat
                hueWeight += sat
            }
            let px = SIMD3(r, g, b)
            if y < 1.0 / 3 { shadow += px; nShadow += 1 }
            else if y > 2.0 / 3 { high += px; nHigh += 1 }
            else { mid += px; nMid += 1 }
            if y < 0.02 { clipLow += 1 }
            if y > 0.98 { clipHigh += 1 }
            hist[min(15, Int(y * 16))] += 1
        }

        rs.sort(); gs.sort(); bs.sort(); ys.sort()
        let fc = Float(count)
        func pct(_ a: [Float], _ p: Float) -> Float { a[min(a.count - 1, max(0, Int(p * Float(a.count - 1))))] }
        func zone(_ s: SIMD3<Float>, _ c: Int) -> SIMD3<Float> { c > 0 ? s / Float(c) : .zero }
        let meanR = sumR / fc, meanG = sumG / fc, meanB = sumB / fc

        return Scopes(
            lumaMean: sumY / fc,
            lumaBlack: pct(ys, 0.02), lumaWhite: pct(ys, 0.98),
            clipLow: Float(clipLow) / fc, clipHigh: Float(clipHigh) / fc,
            lumaHistogram: hist.map { $0 / fc },
            meanRGB: SIMD3(meanR, meanG, meanB),
            blackRGB: SIMD3(pct(rs, 0.02), pct(gs, 0.02), pct(bs, 0.02)),
            whiteRGB: SIMD3(pct(rs, 0.98), pct(gs, 0.98), pct(bs, 0.98)),
            shadowRGB: zone(shadow, nShadow), midRGB: zone(mid, nMid), highRGB: zone(high, nHigh),
            saturationMean: sumSat / fc,
            warmCoolBias: meanR - meanB,
            greenMagentaBias: meanG - (meanR + meanB) / 2,
            hueHistogram: hueHist.map { hueWeight > 0 ? $0 / hueWeight : 0 },
            colorfulPct: Float(nColorful) / fc
        )
    }

    // NSDecimalNumber so JSONSerialization renders clean 3-decimal values, not float noise.
    private static func r3(_ v: Float) -> NSDecimalNumber { NSDecimalNumber(string: String(format: "%.3f", Double(v))) }
    private static func rgb(_ v: SIMD3<Float>) -> [NSDecimalNumber] { [r3(v.x), r3(v.y), r3(v.z)] }

    /// inspect_color's readout of one frame.
    public static func readout(_ s: Scopes) -> [String: Any] {
        [
            "luma": [
                "black": r3(s.lumaBlack), "white": r3(s.lumaWhite), "mean": r3(s.lumaMean),
                "clipLowPct": r3(s.clipLow * 100), "clipHighPct": r3(s.clipHigh * 100),
                "histogram16": s.lumaHistogram.map { r3($0) },
            ],
            "meanRGB": rgb(s.meanRGB),
            "blackRGB": rgb(s.blackRGB), "whiteRGB": rgb(s.whiteRGB),
            "zones": ["shadows": rgb(s.shadowRGB), "mids": rgb(s.midRGB), "highs": rgb(s.highRGB)],
            "saturation": r3(s.saturationMean),
            "balance": ["warmCool": r3(s.warmCoolBias), "greenMagenta": r3(s.greenMagentaBias)],
            "hueHistogram12": s.hueHistogram.map { r3($0) },
            "colorfulPct": r3(s.colorfulPct * 100),
        ]
    }

    /// current − reference for the key metrics, plus knob-mapped hints.
    public static func gap(current c: Scopes, reference r: Scopes) -> [String: Any] {
        var hints: [String] = []
        let db = c.lumaBlack - r.lumaBlack
        if abs(db) > 0.03 { hints.append(db > 0 ? "blacks higher than ref → lower 'blacks' / deepen shadows" : "blacks lower than ref → raise 'blacks'") }
        let dw = c.warmCoolBias - r.warmCoolBias
        if abs(dw) > 0.03 { hints.append(dw > 0 ? "warmer than ref → cooler 'temperature'" : "cooler than ref → warmer 'temperature'") }
        let dg = c.greenMagentaBias - r.greenMagentaBias
        if abs(dg) > 0.02 { hints.append(dg > 0 ? "greener than ref → 'tint' toward magenta" : "more magenta than ref → 'tint' toward green") }
        let dsat = c.saturationMean - r.saturationMean
        if abs(dsat) > 0.03 { hints.append(dsat > 0 ? "more saturated than ref → lower 'saturation'" : "less saturated than ref → raise 'saturation'") }
        return [
            "lumaBlack": r3(db), "lumaWhite": r3(c.lumaWhite - r.lumaWhite), "lumaMean": r3(c.lumaMean - r.lumaMean),
            "warmCool": r3(dw), "greenMagenta": r3(dg), "saturation": r3(dsat),
            "shadowsRGB": rgb(c.shadowRGB - r.shadowRGB),
            "midsRGB": rgb(c.midRGB - r.midRGB),
            "highsRGB": rgb(c.highRGB - r.highRGB),
            "hints": hints,
        ]
    }
}
