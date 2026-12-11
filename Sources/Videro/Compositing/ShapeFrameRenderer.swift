import CoreGraphics
import CoreImage

/// Rasterizes a shape clip at its on-canvas pixel size; FrameRenderer places it like a source frame.
enum ShapeFrameRenderer {
    // NSCache is internally thread-safe; the compositor queue and main thread both hit it.
    nonisolated(unsafe) private static let cache: NSCache<NSString, CIImage> = {
        let cache = NSCache<NSString, CIImage>()
        cache.totalCostLimit = 128 * 1024 * 1024
        cache.countLimit = 512
        return cache
    }()

    private static let maxPixelLength = 8192.0

    /// Premultiplied raster with its origin at zero, sized to the clip's box at `frame`.
    static func image(clip: Clip, frame: Int, renderSize: CGSize) -> CIImage? {
        guard let shape = clip.shape, shape.isVisible else { return nil }
        let size = clip.sizeAt(frame: frame)
        let width = (size.width * renderSize.width).rounded()
        let height = (size.height * renderSize.height).rounded()
        guard width.isFinite, height.isFinite, width >= 1, height >= 1 else { return nil }
        let pixels = CGSize(width: min(width, maxPixelLength), height: min(height, maxPixelLength))
        let strokeScale = renderSize.height / TextLayout.referenceCanvasHeight

        var hasher = Hasher()
        hasher.combine(shape)
        let key = "\(hasher.finalize())|\(Int(pixels.width))x\(Int(pixels.height))|\(strokeScale)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let image = draw(shape, pixels: pixels, strokeScale: strokeScale) else { return nil }
        cache.setObject(image, forKey: key, cost: Int(pixels.width * pixels.height) * 4)
        return image
    }

    static func path(for shape: ClipShape, in rect: CGRect) -> CGPath {
        switch shape.kind {
        case .ellipse:
            return CGPath(ellipseIn: rect, transform: nil)
        case .rectangle, .line:
            let radius = min(1, max(0, shape.cornerRadius)) * min(rect.width, rect.height) / 2
            guard radius > 0 else { return CGPath(rect: rect, transform: nil) }
            return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        }
    }

    private static func draw(_ shape: ClipShape, pixels: CGSize, strokeScale: CGFloat) -> CIImage? {
        guard let ctx = CGContext(
            data: nil, width: Int(pixels.width), height: Int(pixels.height),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        let bounds = CGRect(origin: .zero, size: pixels)

        if let fill = shape.fillColor, fill.a > 0 {
            ctx.addPath(path(for: shape, in: bounds))
            ctx.setFillColor(red: fill.r, green: fill.g, blue: fill.b, alpha: fill.a)
            ctx.fillPath()
        }
        if shape.drawsStroke, let stroke = shape.strokeColor, stroke.a > 0 {
            let lineWidth = min(shape.strokeWidth * strokeScale, min(pixels.width, pixels.height))
            var inset = shape
            let innerRect = bounds.insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
            if innerRect.width > 0, innerRect.height > 0 {
                // Keep the outer corner where the fill's is once the path moves in by half the stroke.
                let outerRadius = shape.cornerRadius * min(bounds.width, bounds.height) / 2
                let innerHalf = min(innerRect.width, innerRect.height) / 2
                inset.cornerRadius = innerHalf > 0 ? max(0, outerRadius - lineWidth / 2) / innerHalf : 0
                ctx.addPath(path(for: inset, in: innerRect))
                ctx.setStrokeColor(red: stroke.r, green: stroke.g, blue: stroke.b, alpha: stroke.a)
                ctx.setLineWidth(lineWidth)
                ctx.strokePath()
            } else {
                ctx.addPath(path(for: shape, in: bounds))
                ctx.setFillColor(red: stroke.r, green: stroke.g, blue: stroke.b, alpha: stroke.a)
                ctx.fillPath()
            }
        }
        guard let cg = ctx.makeImage() else { return nil }
        // No color space: FrameRenderer unpremultiplies it like a source buffer.
        return CIImage(cgImage: cg, options: [.colorSpace: NSNull()])
    }
}
