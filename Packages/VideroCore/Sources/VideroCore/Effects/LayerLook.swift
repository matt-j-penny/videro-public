import Foundation

/// A clip's look at one frame, resolved for a renderer: crop, the enabled effect stack in render order
/// with keyframes evaluated, masks, edge treatment and blend mode. Renderers apply it in this order:
/// crop → effects → masks → edge rounding → transform → opacity and blend.
public struct LayerLook: Codable, Sendable, Equatable {
    public var crop: Crop
    public var effects: [LookEffect]
    public var masks: [LookMask]
    public var edgeRounding: Double
    public var edgeSoftness: Double
    public var blendMode: BlendMode
    /// Spatial params (blur radii, grain size, mask feather) are in source pixels; for text they are pixels
    /// on a canvas this many pixels tall instead.
    public var spatialReferenceHeight: Double?
    /// Frames since the clip started, which animated effects such as grain follow.
    public var frameOffset: Int
}

/// One effect pass with its params resolved for the frame, plus anything precomputed it needs.
public struct LookEffect: Codable, Sendable, Equatable {
    public var type: String
    public var values: [String: Double]
    public var linearizes: Bool
    /// color.lut: the .cube file.
    public var lutPath: String?
    /// color.curves: channel rows then master row; color.hueCurves: one row. RGBA floats, `CurveTables.width` wide.
    public var table: [Float]?
    /// color.wheels: per-channel lift, gain and inverse gamma.
    public var wheels: ColorWheels.Coefficients?
    /// color.temperature: row-major 3×3 on RGB.
    public var matrix: [Double]?
}

public struct LookMask: Codable, Sendable, Equatable {
    public var shape: ClipMask.Shape
    public var geometry: ClipMask.Geometry
    public var feather: Double
    public var expansion: Double
    public var inverted: Bool
    public var cutOut: Bool
    public var effects: [LookEffect]
}


extension LookEffect {
    /// The pass for `effect` at a clip-relative frame, or nil when it renders nothing (disabled, unknown, identity).
    public static func resolve(_ effect: Effect, atOffset offset: Int) -> LookEffect? {
        guard effect.enabled, let spec = EffectCatalog.spec(id: effect.type) else { return nil }
        let values = spec.resolvedValues(effect, atOffset: offset)
        var look = LookEffect(type: effect.type, values: values, linearizes: spec.linearizes)
        switch effect.type {
        case "color.lut":
            guard let path = effect.params["path"]?.string, !path.isEmpty else { return nil }
            look.lutPath = path
        case "color.curves":
            guard let curve = (effect.params["curve"]?.string).flatMap(GradeCurve.init(json:)), !curve.isIdentity else { return nil }
            let tables = curve.lookupTables()
            look.table = tables.channels + tables.master
        case "color.hueCurves":
            guard let curves = (effect.params["curves"]?.string).flatMap(HueCurves.init(json:)), !curves.isIdentity else { return nil }
            look.table = curves.lookupTable()
        case "color.wheels":
            let value = { values[$0] ?? 0 }
            guard !ColorWheels.isNeutral(value) else { return nil }
            look.wheels = ColorWheels.coefficients(value)
        case "color.temperature":
            look.matrix = WhiteBalance.matrix(temperature: values["temperature"] ?? 6500, tint: values["tint"] ?? 0)
        default:
            break
        }
        return look
    }
}

extension Clip {
    /// The look the compositor renders at a timeline frame.
    public func look(at frame: Int) -> LayerLook {
        let offset = frame - startFrame
        if mediaType == .text {
            var effects: [LookEffect] = []
            let radius = blurRadius(at: frame)
            if radius > 0, radius.isFinite,
               let blur = LookEffect.resolve(Effect.make(Effect.gaussianBlurType, [Effect.gaussianBlurRadiusKey: radius]), atOffset: offset) {
                effects.append(blur)
            }
            effects += (self.effects ?? []).filter { $0.type != Effect.gaussianBlurType }.compactMap { LookEffect.resolve($0, atOffset: offset) }
            return LayerLook(crop: Crop(), effects: effects, masks: [], edgeRounding: 0, edgeSoftness: 0,
                             blendMode: compositingBlendMode, spatialReferenceHeight: TextLayout.referenceCanvasHeight,
                             frameOffset: offset)
        }
        let masks = (self.masks ?? []).filter { !$0.isInert }.map { mask in
            LookMask(shape: mask.seed.type, geometry: mask.seed.geometry, feather: mask.feather, expansion: mask.expansion,
                     inverted: mask.inverted, cutOut: mask.removesBackground,
                     effects: mask.effects.compactMap { LookEffect.resolve($0, atOffset: offset) })
        }
        return LayerLook(
            crop: cropAt(frame: frame),
            effects: (effects ?? []).compactMap { LookEffect.resolve($0, atOffset: offset) },
            masks: masks,
            edgeRounding: edgeRounding.isFinite ? min(1, max(0, edgeRounding)) : 0,
            edgeSoftness: edgeSoftness.isFinite ? min(1, max(0, edgeSoftness)) : 0,
            blendMode: compositingBlendMode,
            spatialReferenceHeight: nil,
            frameOffset: offset
        )
    }
}
