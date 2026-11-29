import Foundation

public struct HueTargetInput: Decodable {
    public let targetHue: Double
    public let hueShift: Double?
    public let satScale: Double?
    public let lumShift: Double?
}
public struct HueCurvesInput: Decodable { public let targets: [HueTargetInput]? }
public struct LutInput: Decodable { public let path: String?; public let strength: Double? }

public struct ApplyColorInput: DecodableToolArgs {
    public let clipIds: [String]
    public let reset: Bool?
    public let exposure: Double?
    public let contrast: Double?
    public let saturation: Double?
    public let vibrance: Double?
    public let temperature: Double?
    public let tint: Double?
    public let highlights: Double?
    public let shadows: Double?
    public let blacks: Double?
    public let whites: Double?
    public let shadowsHue: Double?; public let shadowsAmount: Double?; public let shadowsLum: Double?
    public let midsHue: Double?; public let midsAmount: Double?; public let midsGamma: Double?
    public let highsHue: Double?; public let highsAmount: Double?; public let highsGain: Double?
    public let masterCurve: [[Double]]?
    public let redCurve: [[Double]]?
    public let greenCurve: [[Double]]?
    public let blueCurve: [[Double]]?
    public let hueCurves: HueCurvesInput?
    public let lut: LutInput?
    public static let allowedKeys: Set<String> = [
        "clipIds", "reset", "exposure", "contrast", "saturation", "vibrance", "temperature", "tint",
        "highlights", "shadows", "blacks", "whites",
        "shadowsHue", "shadowsAmount", "shadowsLum",
        "midsHue", "midsAmount", "midsGamma",
        "highsHue", "highsAmount", "highsGain",
        "masterCurve", "redCurve", "greenCurve", "blueCurve",
        "hueCurves", "lut",
    ]
    public var hasAnyParam: Bool {
        [exposure, contrast, saturation, vibrance, temperature, tint, highlights, shadows, blacks, whites,
         shadowsHue, shadowsAmount, shadowsLum, midsHue, midsAmount, midsGamma, highsHue, highsAmount, highsGain]
            .contains { $0 != nil }
            || [masterCurve, redCurve, greenCurve, blueCurve].contains { $0 != nil }
            || (hueCurves?.targets?.isEmpty == false)
            || lut != nil
    }
}

extension GradeState {
    public static let colorObjectAllowedKeys: Set<String> = ApplyColorInput.allowedKeys
        .subtracting(["clipIds", "reset", "hueCurves"])
        .union(["hueCurvesRaw"])

    /// The clip's grade in apply_color vocabulary; nil when ungraded. Round-trips via
    /// apply_color's `color` parameter (hue curves come back raw — they compile one-way).
    public static func colorObject(from effects: [Effect]?) -> [String: Any]? {
        guard let effects, effects.contains(where: { $0.type.hasPrefix("color.") }) else { return nil }
        let s = GradeState(effects: effects)
        var out: [String: Any] = [:]
        let knobs: [(String, Double?)] = [
            ("exposure", s.exposure), ("contrast", s.contrast), ("saturation", s.saturation),
            ("vibrance", s.vibrance), ("temperature", s.temperature), ("tint", s.tint),
            ("highlights", s.highlights), ("shadows", s.shadows), ("blacks", s.blacks), ("whites", s.whites),
            ("shadowsHue", s.shadowsHue), ("shadowsAmount", s.shadowsAmount), ("shadowsLum", s.shadowsLum),
            ("midsHue", s.midsHue), ("midsAmount", s.midsAmount), ("midsGamma", s.midsGamma),
            ("highsHue", s.highsHue), ("highsAmount", s.highsAmount), ("highsGain", s.highsGain),
        ]
        // Wheels store every zone; neutral values aren't part of the grade's meaning.
        let neutral: [String: Double] = ["shadowsLum": 0, "midsGamma": 1, "highsGain": 1, "shadowsAmount": 0, "midsAmount": 0, "highsAmount": 0]
        for (k, v) in knobs {
            guard let v, v != neutral[k] else { continue }
            out[k] = v
        }
        for zone in ["shadows", "mids", "highs"] where out["\(zone)Amount"] == nil {
            out.removeValue(forKey: "\(zone)Hue")
        }
        func pts(_ p: [CurvePoint]) -> [[Double]]? { p.isEmpty ? nil : p.map { [$0.x, $0.y] } }
        if let c = s.curve {
            if let v = pts(c.master) { out["masterCurve"] = v }
            if let v = pts(c.red) { out["redCurve"] = v }
            if let v = pts(c.green) { out["greenCurve"] = v }
            if let v = pts(c.blue) { out["blueCurve"] = v }
        }
        if let hc = s.hueCurves {
            var raw: [String: Any] = [:]
            if let v = pts(hc.hueVsHue) { raw["hueVsHue"] = v }
            if let v = pts(hc.hueVsSat) { raw["hueVsSat"] = v }
            if let v = pts(hc.hueVsLum) { raw["hueVsLum"] = v }
            if !raw.isEmpty { out["hueCurvesRaw"] = raw }
        }
        if let path = s.lutPath {
            out["lut"] = ["path": path, "strength": s.lutIntensity ?? 1] as [String: Any]
        }
        return out.isEmpty ? nil : out
    }
}

private func clamp3(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }

public struct GradeState {
    public var exposure, temperature, tint, contrast, highlights, shadows, blacks, whites: Double?
    public var shadowsHue, shadowsAmount, shadowsLum: Double?
    public var midsHue, midsAmount, midsGamma: Double?
    public var highsHue, highsAmount, highsGain: Double?
    public var vibrance, saturation: Double?
    public var curve: GradeCurve?
    public var hueCurves: HueCurves?
    public var lutPath: String?
    public var lutIntensity: Double?

    public init(effects: [Effect]?) {
        guard let effects else { return }
        for e in effects {
            let p = e.params
            switch e.type {
            case "color.exposure": exposure = p["ev"]?.value
            case "color.temperature": temperature = p["temperature"]?.value; tint = p["tint"]?.value
            case "color.contrast": contrast = p["amount"]?.value
            case "color.highlightsShadows": highlights = p["highlights"]?.value; shadows = p["shadows"]?.value
            case "color.blacksWhites": blacks = p["blacks"]?.value; whites = p["whites"]?.value
            case "color.vibrance": vibrance = p["amount"]?.value
            case "color.saturation": saturation = p["amount"]?.value
            case "color.curves": curve = (p["curve"]?.string).flatMap { GradeCurve(json: $0) }
            case "color.hueCurves": hueCurves = (p["curves"]?.string).flatMap { HueCurves(json: $0) }
            case "color.lut": lutPath = p["path"]?.string; lutIntensity = p["intensity"]?.value
            case "color.wheels":
                (shadowsHue, shadowsAmount) = Self.hueAmount(p["lift_x"]?.value ?? 0, p["lift_y"]?.value ?? 0)
                shadowsLum = p["lift_m"]?.value
                (midsHue, midsAmount) = Self.hueAmount(p["gamma_x"]?.value ?? 0, p["gamma_y"]?.value ?? 0)
                midsGamma = p["gamma_m"]?.value
                (highsHue, highsAmount) = Self.hueAmount(p["gain_x"]?.value ?? 0, p["gain_y"]?.value ?? 0)
                highsGain = p["gain_m"]?.value
            default: break
            }
        }
    }

    /// A pasted `color` object — the shape colorObject(from:) emits.
    public init(colorDict d: [String: Any]) {
        func dv(_ k: String) -> Double? { (d[k] as? NSNumber)?.doubleValue }
        exposure = dv("exposure"); contrast = dv("contrast"); saturation = dv("saturation")
        vibrance = dv("vibrance"); temperature = dv("temperature"); tint = dv("tint")
        highlights = dv("highlights"); shadows = dv("shadows"); blacks = dv("blacks"); whites = dv("whites")
        shadowsHue = dv("shadowsHue"); shadowsAmount = dv("shadowsAmount"); shadowsLum = dv("shadowsLum")
        midsHue = dv("midsHue"); midsAmount = dv("midsAmount"); midsGamma = dv("midsGamma")
        highsHue = dv("highsHue"); highsAmount = dv("highsAmount"); highsGain = dv("highsGain")

        func points(_ raw: Any?) -> [CurvePoint] {
            (raw as? [[Any]])?.compactMap { row in
                guard row.count >= 2,
                      let x = (row[0] as? NSNumber)?.doubleValue,
                      let y = (row[1] as? NSNumber)?.doubleValue else { return nil }
                return CurvePoint(x: x, y: y)
            } ?? []
        }
        let master = points(d["masterCurve"]), red = points(d["redCurve"])
        let green = points(d["greenCurve"]), blue = points(d["blueCurve"])
        if !(master.isEmpty && red.isEmpty && green.isEmpty && blue.isEmpty) {
            var c = GradeCurve()
            c.master = master; c.red = red; c.green = green; c.blue = blue
            curve = c
        }
        if let raw = d["hueCurvesRaw"] as? [String: Any] {
            var hc = HueCurves()
            hc.hueVsHue = points(raw["hueVsHue"])
            hc.hueVsSat = points(raw["hueVsSat"])
            hc.hueVsLum = points(raw["hueVsLum"])
            if !hc.isIdentity { hueCurves = hc }
        }
        if let lut = d["lut"] as? [String: Any] {
            lutPath = lut["path"] as? String
            lutIntensity = (lut["strength"] as? NSNumber)?.doubleValue
        }
    }

    public mutating func apply(_ i: ApplyColorInput, lutDestPath: String?) {
        if let v = i.exposure { exposure = v }
        if let v = i.temperature { temperature = v }
        if let v = i.tint { tint = v }
        if let v = i.contrast { contrast = v }
        if let v = i.highlights { highlights = v }
        if let v = i.shadows { shadows = v }
        if let v = i.blacks { blacks = v }
        if let v = i.whites { whites = v }
        if let v = i.shadowsHue { shadowsHue = v }
        if let v = i.shadowsAmount { shadowsAmount = v }
        if let v = i.shadowsLum { shadowsLum = v }
        if let v = i.midsHue { midsHue = v }
        if let v = i.midsAmount { midsAmount = v }
        if let v = i.midsGamma { midsGamma = v }
        if let v = i.highsHue { highsHue = v }
        if let v = i.highsAmount { highsAmount = v }
        if let v = i.highsGain { highsGain = v }
        if let v = i.vibrance { vibrance = v }
        if let v = i.saturation { saturation = v }
        func points(_ arr: [[Double]]?) -> [CurvePoint]? {
            arr?.compactMap { $0.count >= 2 ? CurvePoint(x: clamp3($0[0]), y: clamp3($0[1])) : nil }
        }
        if i.masterCurve != nil || i.redCurve != nil || i.greenCurve != nil || i.blueCurve != nil {
            var c = curve ?? GradeCurve()
            if let p = points(i.masterCurve) { c.master = p }
            if let p = points(i.redCurve) { c.red = p }
            if let p = points(i.greenCurve) { c.green = p }
            if let p = points(i.blueCurve) { c.blue = p }
            curve = c
        }
        if let targets = i.hueCurves?.targets, !targets.isEmpty { hueCurves = Self.compileHueCurves(targets) }
        if let dest = lutDestPath {
            lutPath = dest
            lutIntensity = (i.lut?.strength).map { clamp3(min(1, max(0, $0))) } ?? 1
        } else if let st = i.lut?.strength {
            lutIntensity = clamp3(min(1, max(0, st)))   // re-blend the existing LUT
        }
    }

    /// Emits effects in Effect.canonicalOrder so an agent grade renders identically to the UI's.
    public func buildStack() -> [Effect] {
        var stack: [Effect] = []
        if let v = exposure { stack.append(.make("color.exposure", ["ev": clamp3(v)])) }
        if let v = contrast { stack.append(.make("color.contrast", ["amount": clamp3(v)])) }
        if highlights != nil || shadows != nil {
            stack.append(.make("color.highlightsShadows", ["highlights": clamp3(highlights ?? 0), "shadows": clamp3(shadows ?? 0)]))
        }
        if blacks != nil || whites != nil {
            stack.append(.make("color.blacksWhites", ["blacks": clamp3(blacks ?? 0), "whites": clamp3(whites ?? 0)]))
        }
        if temperature != nil || tint != nil {
            stack.append(.make("color.temperature", ["temperature": clamp3(temperature ?? 6500), "tint": clamp3(tint ?? 0)]))
        }
        if let v = vibrance { stack.append(.make("color.vibrance", ["amount": clamp3(v)])) }
        if let v = saturation { stack.append(.make("color.saturation", ["amount": clamp3(v)])) }
        let wheelFields = [shadowsHue, shadowsAmount, shadowsLum, midsHue, midsAmount, midsGamma, highsHue, highsAmount, highsGain]
        if wheelFields.contains(where: { $0 != nil }) {
            let (lx, ly) = Self.xy(shadowsHue, shadowsAmount)
            let (gx, gy) = Self.xy(midsHue, midsAmount)
            let (hx, hy) = Self.xy(highsHue, highsAmount)
            stack.append(.make("color.wheels", [
                "lift_x": clamp3(lx), "lift_y": clamp3(ly), "lift_m": clamp3(shadowsLum ?? 0),
                "gamma_x": clamp3(gx), "gamma_y": clamp3(gy), "gamma_m": clamp3(midsGamma ?? 1),
                "gain_x": clamp3(hx), "gain_y": clamp3(hy), "gain_m": clamp3(highsGain ?? 1),
            ]))
        }
        if let curve, !curve.isIdentity, let json = curve.encoded() {
            var e = Effect(type: "color.curves")
            e.params["curve"] = EffectParam(string: json)
            stack.append(e)
        }
        if let hueCurves, !hueCurves.isIdentity, let json = hueCurves.encoded() {
            var e = Effect(type: "color.hueCurves")
            e.params["curves"] = EffectParam(string: json)
            stack.append(e)
        }
        if let lutPath {
            stack.append(Effect(type: "color.lut", params: [
                "path": EffectParam(string: lutPath),
                "intensity": EffectParam(value: clamp3(lutIntensity ?? 1)),
            ]))
        }
        return stack
    }

    /// Compiles semantic hue targets into the three hue curves. Each target writes a localized
    /// bump (peak at the target hue, neutral anchors ±band away) into whichever channels it touches.
    public static func compileHueCurves(_ targets: [HueTargetInput]) -> HueCurves {
        let band = 0.06   // ~22° selectivity
        func wrap01(_ v: Double) -> Double { let m = v.truncatingRemainder(dividingBy: 1); return m < 0 ? m + 1 : m }
        func bump(_ pts: inout [CurvePoint], _ center: Double, _ y: Double) {
            pts.append(CurvePoint(x: wrap01(center), y: y))
            pts.append(CurvePoint(x: wrap01(center - band), y: HueCurves.neutralY))
            pts.append(CurvePoint(x: wrap01(center + band), y: HueCurves.neutralY))
        }
        func finalize(_ pts: [CurvePoint]) -> [CurvePoint] {
            guard !pts.isEmpty else { return [] }
            // Sort by x; on a collision keep the more extreme (non-neutral) point.
            var byX: [Double: CurvePoint] = [:]
            for p in pts.sorted(by: { abs($0.y - HueCurves.neutralY) < abs($1.y - HueCurves.neutralY) }) {
                byX[clamp3(p.x)] = CurvePoint(x: clamp3(p.x), y: clamp3(p.y))
            }
            return byX.values.sorted { $0.x < $1.x }
        }
        var hue: [CurvePoint] = [], sat: [CurvePoint] = [], lum: [CurvePoint] = []
        for t in targets {
            let center = wrap01(t.targetHue / 360)
            if let hs = t.hueShift, abs(hs) > 1e-6 {
                bump(&hue, center, HueCurves.neutralY + max(-30, min(30, hs)) / 60)
            }
            if let ss = t.satScale, abs(ss - 1) > 1e-6 {
                bump(&sat, center, HueCurves.neutralY + (max(0, min(2, ss)) - 1) / 2)
            }
            if let ls = t.lumShift, abs(ls) > 1e-6 {
                bump(&lum, center, HueCurves.neutralY + max(-0.5, min(0.5, ls)))
            }
        }
        var hc = HueCurves()
        hc.hueVsHue = finalize(hue); hc.hueVsSat = finalize(sat); hc.hueVsLum = finalize(lum)
        return hc
    }

    private static func hueAmount(_ x: Double, _ y: Double) -> (Double?, Double?) {
        let amt = (x * x + y * y).squareRoot()
        guard amt > 1e-6 else { return (nil, nil) }
        var deg = atan2(y, x) * 180 / .pi
        if deg < 0 { deg += 360 }
        return (deg, amt)
    }

    private static func xy(_ hue: Double?, _ amount: Double?) -> (Double, Double) {
        let a = (hue ?? 0) * .pi / 180, r = amount ?? 0
        return (r * cos(a), r * sin(a))
    }
}
