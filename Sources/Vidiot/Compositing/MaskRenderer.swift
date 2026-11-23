import CoreImage

/// Applies a clip's masks in source-pixel space: effects only inside each mask, or the clip cut out to it.
enum MaskRenderer {
    /// `natSize` and `preferredTransform` describe the clip's display frame, which mask geometry is measured in.
    static func apply(
        _ masks: [ClipMask],
        to input: CIImage,
        natSize: CGSize,
        preferredTransform: CGAffineTransform,
        srcHeight: CGFloat,
        atOffset offset: Int
    ) -> CIImage {
        var image = input
        for mask in masks where !mask.isInert {
            let matte = matte(for: mask, natSize: natSize)
                // Display space (top-left origin) → source pixels → CI's bottom-left origin.
                .transformed(by: preferredTransform.inverted().concatenating(
                    CGAffineTransform(translationX: 0, y: srcHeight).scaledBy(x: 1, y: -1)))
                .composited(over: CIImage(color: mask.inverted ? .white : .black))
                .cropped(to: image.extent)

            var inside = image
            for effect in mask.effects where effect.enabled {
                guard let descriptor = EffectRegistry.descriptor(id: effect.type) else { continue }
                inside = descriptor.render(inside, effect: effect, atOffset: offset)
            }
            image = inside.cropped(to: image.extent).applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: image,
                kCIInputMaskImageKey: matte,
            ])

            if mask.removesBackground {
                // Blend premultiplied so the feathered edge fades alpha without darkening the colour.
                image = image.premultiplyingAlpha()
                    .applyingFilter("CIBlendWithMask", parameters: [
                        kCIInputBackgroundImageKey: CIImage(color: .clear).cropped(to: image.extent),
                        kCIInputMaskImageKey: matte,
                    ])
                    .unpremultiplyingAlpha()
            }
        }
        return image
    }

    /// White inside the shape and transparent outside (black inside when inverted), in display coordinates.
    static func matte(for mask: ClipMask, natSize: CGSize) -> CIImage {
        let scale = natSize.height / 1080
        let g = mask.seed.geometry
        let width = max(1, g.width * natSize.width + 2 * mask.expansion * scale)
        let height = max(1, g.height * natSize.height + 2 * mask.expansion * scale)
        let fill: CIColor = mask.inverted ? .black : .white

        let unit: CIImage
        switch mask.seed.type {
        case .rectangle:
            unit = CIImage(color: fill).cropped(to: CGRect(x: -0.5, y: -0.5, width: 1, height: 1))
        case .ellipse:
            // A disc of diameter 1: the gradient's edge is a hair wide so the shape stays crisp before feathering.
            unit = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(x: 0, y: 0),
                "inputRadius0": 0.4995,
                "inputRadius1": 0.5,
                "inputColor0": fill,
                "inputColor1": CIColor.clear,
            ])?.outputImage?.cropped(to: CGRect(x: -0.5, y: -0.5, width: 1, height: 1)) ?? CIImage.empty()
        }

        var shape = unit.transformed(by:
            CGAffineTransform(translationX: g.centerX * natSize.width, y: g.centerY * natSize.height)
                .rotated(by: g.rotation * .pi / 180)
                .scaledBy(x: width, y: height))
        let feather = mask.feather * scale
        if feather > 0.01 {
            shape = shape.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: feather])
        }
        return shape
    }
}
