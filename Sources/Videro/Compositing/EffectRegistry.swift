import CoreImage
import Foundation

/// Numeric/string param values resolved for one frame
struct ResolvedEffectParams: Sendable {
    let values: [String: Double]
    let strings: [String: String]
    var frame: Int = 0   // timeline frame, for effects that animate (e.g. grain)
    var spatialScale: Double = 1

    func value(_ key: String) -> Double { values[key] ?? 0 }
    func string(_ key: String) -> String? { strings[key] }
}

/// A VideroCore effect spec with its Core Image renderer.
struct EffectDescriptor: Identifiable, Sendable {
    typealias Apply = @Sendable (CIImage, ResolvedEffectParams, CGRect) -> CIImage

    let spec: EffectSpec
    let apply: Apply

    var id: String { spec.id }
    var displayName: String { spec.displayName }
    var category: String { spec.category }
    var params: [EffectParamSpec] { spec.params }
    var linearizes: Bool { spec.linearizes }
    var resourceKey: String? { spec.resourceKey }

    func makeEffect() -> Effect { spec.makeEffect() }

    func resolve(_ effect: Effect, atOffset offset: Int, spatialScale: Double = 1) -> ResolvedEffectParams {
        ResolvedEffectParams(
            values: spec.resolvedValues(effect, atOffset: offset),
            strings: effect.params.compactMapValues(\.string),
            frame: offset,
            spatialScale: spatialScale
        )
    }

    /// Full application incl. optional linear-light wrapping.
    func render(_ image: CIImage, effect: Effect, atOffset offset: Int, spatialScale: Double = 1) -> CIImage {
        let params = resolve(effect, atOffset: offset, spatialScale: spatialScale)
        let extent = image.extent
        var working = image
        if linearizes {
            working = working.applyingFilter("CISRGBToneCurveToLinear")
        }
        working = apply(working, params, extent)
        if linearizes {
            working = working.applyingFilter("CILinearToSRGBToneCurve")
        }
        return working
    }
}

enum EffectRegistry {
    static let all: [EffectDescriptor] = EffectCatalog.all.compactMap { spec in
        renderers[spec.id].map { EffectDescriptor(spec: spec, apply: $0) }
    }

    static let byId: [String: EffectDescriptor] = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    static func descriptor(id: String) -> EffectDescriptor? { byId[id] }

    private static let renderers: [String: EffectDescriptor.Apply] = [
        "color.exposure": { image, p, _ in
            image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: p.value("ev")])
        },
        "color.contrast": { image, p, _ in
            image.applyingFilter("CIColorControls", parameters: [
                kCIInputContrastKey: p.value("amount"),
            ])
        },
        "color.saturation": { image, p, _ in
            image.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: p.value("amount"),
            ])
        },
        "color.temperature": { image, p, _ in
            image.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: p.value("temperature"), y: p.value("tint")),
                "inputTargetNeutral": CIVector(x: 6500, y: 0),
            ])
        },
        "color.highlightsShadows": { image, p, _ in
            HighlightsShadowsKernel.apply(image, highlights: p.value("highlights"),
                                          shadows: p.value("shadows"))
        },
        "color.blacksWhites": { image, p, _ in
            LevelsKernel.apply(image, blacks: p.value("blacks"), whites: p.value("whites"))
        },
        "color.vibrance": { image, p, _ in
            image.applyingFilter("CIVibrance", parameters: ["inputAmount": p.value("amount")])
        },
        "color.wheels": { image, p, _ in
            WheelsKernel.apply(image, params: p)
        },
        "color.hueCurves": { image, p, _ in
            guard let json = p.string("curves"), let curves = HueCurves(json: json) else { return image }
            return HueCurveKernel.apply(image, curves: curves)
        },
        "color.lut": { image, p, _ in
            guard let path = p.string("path"), let cube = LUTLoader.load(path: path) else { return image }
            return LUTTetraKernel.apply(image, cube: cube, key: path, intensity: p.value("intensity"))
        },
        "color.curves": { image, p, _ in
            guard let json = p.string("curve"), let curve = GradeCurve(json: json) else { return image }
            return GradeCurveKernel.apply(image, curve: curve)
        },
        "blur.gaussian": { image, p, extent in
            let radius = p.value("radius") * p.spatialScale
            guard radius > 0 else { return image }
            return image.premultiplyingAlpha()
                .clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
                .cropped(to: extent)
                .unpremultiplyingAlpha()
        },
        "blur.sharpen": { image, p, extent in
            image.clampedToExtent()
                .applyingFilter("CISharpenLuminance", parameters: [
                    kCIInputSharpnessKey: p.value("amount"),
                ])
                .cropped(to: extent)
        },
        "blur.noiseReduction": { image, p, _ in
            let amount = p.value("amount")
            guard amount > 0 else { return image }
            return image.applyingFilter("CINoiseReduction", parameters: [
                "inputNoiseLevel": amount * 0.1,
                "inputSharpness": 0.4,
            ])
        },
        "blur.motion": { image, p, extent in
            let radius = p.value("radius")
            guard radius > 0 else { return image }
            return image.clampedToExtent()
                .applyingFilter("CIMotionBlur", parameters: [
                    kCIInputRadiusKey: radius,
                    kCIInputAngleKey: p.value("angle") * .pi / 180,
                ])
                .cropped(to: extent)
        },
        "stylize.invert": { image, _, _ in
            return image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: -1, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: -1, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: -1, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBiasVector": CIVector(x: 1, y: 1, z: 1, w: 0),
            ])
        },
        "stylize.grain": { image, p, _ in
            GrainKernel.apply(image, amount: p.value("amount"), size: p.value("size"), frame: p.frame)
        },
        "stylize.vignette": { image, p, extent in
            VignetteKernel.apply(image, extent: extent, amount: p.value("amount"),
                                 midpoint: p.value("midpoint"), roundness: p.value("roundness"),
                                 feather: p.value("feather"))
        },
        "stylize.glow": { image, p, extent in
            GlowKernel.apply(image, extent: extent, intensity: p.value("intensity"),
                             radius: p.value("radius"), threshold: p.value("threshold"),
                             warmth: p.value("warmth"))
        },
        "detail.clarity": { image, p, extent in
            ClarityKernel.apply(image, extent: extent, clarity: p.value("clarity"), dehaze: p.value("dehaze"))
        },
        "key.chroma": { image, p, _ in
            ChromaKeyKernel.apply(image, keyHue: p.value("keyHue"), tolerance: p.value("tolerance"),
                                  softness: p.value("softness"), spill: p.value("spill"))
        },
    ]
}
