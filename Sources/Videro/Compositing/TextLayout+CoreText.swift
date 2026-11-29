import AppKit
import CoreText

/// CoreText measurement and framing for the shared text layout rules.
extension TextLayout {
    /// The Mac's raw measurer: CoreText's suggested frame size for the measurement's attributed string.
    static func measure(_ measurement: TextMeasurement) -> TextSize {
        let string = NSAttributedString(
            string: measurement.text,
            attributes: measurement.style.attributes(size: CGFloat(measurement.renderSize), includeColor: false)
        )
        let size = suggestedSize(for: string, maxWidth: measurement.maxWidth.map { CGFloat($0) } ?? .greatestFiniteMagnitude)
        return TextSize(width: Double(size.width), height: Double(size.height))
    }

    static func naturalSize(content: String, style: TextStyle, maxWidth: CGFloat, canvasHeight: CGFloat) -> CGSize {
        let size = naturalSize(
            content: content, style: style, maxWidth: Double(maxWidth), canvasHeight: Double(canvasHeight), measure: measure
        )
        return CGSize(width: size.width, height: size.height)
    }

    static func frame(
        for attributedString: NSAttributedString,
        in box: CGRect,
        verticallySizedFor sizingString: NSAttributedString? = nil
    ) -> CTFrame {
        let textFramesetter = framesetter(for: attributedString)
        let measurementString = measurementString(for: sizingString ?? attributedString)
        let measurementFramesetter = measurementString === attributedString
            ? textFramesetter
            : framesetter(for: measurementString)
        let contentHeight = suggestedSize(using: measurementFramesetter, maxWidth: box.width).height
        let frameHeight = min(box.height, ceil(contentHeight))
        let centeredBox = CGRect(
            x: box.minX,
            y: box.midY - frameHeight / 2,
            width: box.width,
            height: frameHeight
        )
        let path = CGPath(rect: centeredBox, transform: nil)
        return CTFramesetterCreateFrame(textFramesetter, CFRange(location: 0, length: 0), path, nil)
    }

    private static func suggestedSize(for attributedString: NSAttributedString, maxWidth: CGFloat) -> CGSize {
        suggestedSize(using: framesetter(for: measurementString(for: attributedString)), maxWidth: maxWidth)
    }

    private static func measurementString(for attributedString: NSAttributedString) -> NSAttributedString {
        if attributedString.string.last?.isNewline == true {
            // CoreText omits a final empty line unless measurement includes a zero-width glyph.
            let mutable = NSMutableAttributedString(attributedString: attributedString)
            var attributes = attributedString.attributes(at: attributedString.length - 1, effectiveRange: nil)
            attributes[.kern] = 0
            mutable.append(NSAttributedString(string: "\u{200B}", attributes: attributes))
            return mutable
        }
        return attributedString
    }

    private static func suggestedSize(using framesetter: CTFramesetter, maxWidth: CGFloat) -> CGSize {
        return CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRange(location: 0, length: 0),
            nil,
            CGSize(width: maxWidth, height: .greatestFiniteMagnitude),
            nil
        )
    }

    private static func framesetter(for attributedString: NSAttributedString) -> CTFramesetter {
        CTFramesetterCreateWithAttributedString(attributedString as CFAttributedString)
    }
}
