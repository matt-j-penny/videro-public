import Foundation

public struct TextSize: Equatable, Sendable {
    public var width: Double
    public var height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

/// One raw measurement: the bounding size of `text` set in `style` at `renderSize` pixels, wrapped at `maxWidth`.
public struct TextMeasurement: Equatable, Sendable {
    /// Displayed text, case already applied; never empty.
    public var text: String
    /// The font-scaled style; its fontScale is 1.
    public var style: TextStyle
    /// Font size in render pixels.
    public var renderSize: Double
    /// Wrap width in render pixels; nil lays each paragraph on one line.
    public var maxWidth: Double?

    public init(text: String, style: TextStyle, renderSize: Double, maxWidth: Double?) {
        self.text = text
        self.style = style
        self.renderSize = renderSize
        self.maxWidth = maxWidth
    }

    /// Extra space after each character, in render pixels.
    public var trackingPixels: Double { style.tracking * pixelsPerPoint }
    /// Extra space between lines, in render pixels.
    public var lineSpacingPixels: Double { style.lineSpacing * pixelsPerPoint }

    private var pixelsPerPoint: Double {
        let ratio = renderSize / max(1, style.fontSize * style.fontScale)
        return ratio.isFinite ? ratio : 0
    }
}

/// Measures text with the host's fonts: CoreText on the Mac, the Windows app's font engine there.
public typealias TextMeasurer = (TextMeasurement) throws -> TextSize

/// Text box sizing shared by placement, auto-fit and captions; only raw measurement comes from the host.
public enum TextLayout {
    public static let shadowPadding = 12.0
    public static let referenceCanvasHeight = 1080.0
    /// The widest an auto-fit text box grows, as a fraction of canvas width.
    public static let maxWidthRatio = 0.9

    /// Size in canvas pixels of a box that holds `content`, including shadow, outline and background room.
    public static func naturalSize(
        content: String,
        style: TextStyle,
        maxWidth: Double?,
        canvasHeight: Double,
        measure: TextMeasurer
    ) rethrows -> TextSize {
        let visualScale = style.fontScale
        let style = style.scaledVisualStyle
        let displayText = style.displayText(content)
        let canvasScale = canvasHeight / referenceCanvasHeight
        let renderSize = style.fontSize * canvasScale
        let scaledMaxWidth = maxWidth.map { $0 * visualScale }.flatMap { $0.isFinite && $0 < .greatestFiniteMagnitude ? $0 : nil }
        let bounding = try measure(TextMeasurement(
            text: displayText.isEmpty ? " " : displayText,
            style: style,
            renderSize: renderSize,
            maxWidth: scaledMaxWidth
        ))
        // Four reference pixels absorb canvas→preview scale rounding.
        let slack = max(0, visualScale) * 4
        let shadowBlur = max(0, style.shadow.blur)
        let shadowX = style.shadow.enabled
            ? max(shadowPadding * visualScale, shadowBlur + abs(style.shadow.offsetX)) * canvasScale * 2
            : 0
        let shadowY = style.shadow.enabled
            ? max(shadowPadding * visualScale, shadowBlur + abs(style.shadow.offsetY)) * canvasScale * 2
            : 0
        let borderPad = style.border.enabled ? style.glyphBorderPadding(renderSize: renderSize) * 2 : 0
        let backgroundPadX = style.background.enabled ? max(0, style.background.paddingX) * canvasScale * 2 : 0
        let backgroundPadY = style.background.enabled ? max(0, style.background.paddingY) * canvasScale * 2 : 0
        return TextSize(
            width: max(1, bounding.width.rounded(.up) + shadowX + borderPad + backgroundPadX + slack),
            height: max(1, bounding.height.rounded(.up) + shadowY + borderPad + backgroundPadY + slack)
        )
    }

    /// An auto-fit box centered on the canvas.
    public static func centeredTransform(
        content: String,
        style: TextStyle,
        canvasWidth: Double,
        canvasHeight: Double,
        measure: TextMeasurer
    ) rethrows -> Transform {
        let natural = try naturalSize(
            content: content, style: style, maxWidth: canvasWidth * maxWidthRatio, canvasHeight: canvasHeight, measure: measure
        )
        let w = natural.width / canvasWidth
        let h = natural.height / canvasHeight
        return Transform(topLeft: ((1 - w) / 2, (1 - h) / 2), width: w, height: h)
    }
}

extension TextStyle {
    /// Room an outline adds on each side, in render pixels.
    public func glyphBorderPadding(renderSize: Double) -> Double {
        (renderSize * max(0, border.width) / max(1, fontSize * fontScale)).rounded(.up)
    }
}

extension Clip {
    /// Resizes a text clip's box to its content, keeping its alignment edge and vertical center.
    /// Scale keyframes follow the size change. Returns whether anything changed.
    @discardableResult
    public mutating func fitTextToContent(canvasWidth: Double, canvasHeight: Double, measure: TextMeasurer) rethrows -> Bool {
        guard mediaType == .text else { return false }
        let style = textStyle ?? TextStyle()
        let natural = try TextLayout.naturalSize(
            content: textContent ?? " ",
            style: style,
            maxWidth: canvasWidth * TextLayout.maxWidthRatio,
            canvasHeight: canvasHeight,
            measure: measure
        )
        let needW = natural.width / canvasWidth
        let needH = natural.height / canvasHeight
        let currentW = transform.width
        let currentH = transform.height
        if abs(needW - currentW) < 0.0001 && abs(needH - currentH) < 0.0001 { return false }
        let tl = transform.topLeft
        let cy = tl.y + currentH / 2
        let cx: Double
        switch style.alignment {
        case .left: cx = tl.x + needW / 2
        case .right: cx = (tl.x + currentW) - needW / 2
        case .center: cx = tl.x + currentW / 2
        }
        if var track = scaleTrack, currentW > 0, currentH > 0 {
            for index in track.keyframes.indices {
                track.keyframes[index].value.a *= needW / currentW
                track.keyframes[index].value.b *= needH / currentH
            }
            scaleTrack = track
        }
        transform.centerX = cx
        transform.centerY = cy
        transform.width = needW
        transform.height = needH
        return true
    }
}
