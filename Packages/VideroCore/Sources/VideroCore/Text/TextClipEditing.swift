import Foundation

extension Clip {
    /// The inspector's text style edit: a static blur change drops blur keyframes, and layout changes refit the box.
    public mutating func editTextStyle(
        fitToContent: Bool,
        canvasWidth: Double,
        canvasHeight: Double,
        measure: TextMeasurer,
        _ modify: (inout TextStyle) throws -> Void
    ) rethrows {
        var style = textStyle ?? TextStyle()
        let blur = style.blur
        try modify(&style)
        textStyle = style
        if style.blur != blur { setBlurKeyframeTrack(nil) }
        if fitToContent {
            _ = try fitTextToContent(canvasWidth: canvasWidth, canvasHeight: canvasHeight, measure: measure)
        }
    }

    /// Sets the text and refits its box; word styles past the new words are dropped.
    public mutating func setTextContent(
        _ content: String,
        canvasWidth: Double,
        canvasHeight: Double,
        measure: TextMeasurer
    ) rethrows {
        textContent = content
        pruneWordStyles()
        _ = try fitTextToContent(canvasWidth: canvasWidth, canvasHeight: canvasHeight, measure: measure)
    }

    /// The text size the inspector shows at `frame`: the font size scaled by any size keyframes.
    public func textSize(at frame: Int) -> Double {
        textStyleAt(frame: frame).scaledVisualStyle.fontSize
    }

    /// Sets the text size at `frame`: a size keyframe when size is animated, otherwise the font size, refitting the box.
    public mutating func setTextSize(
        _ size: Double,
        at frame: Int,
        canvasWidth: Double,
        canvasHeight: Double,
        measure: TextMeasurer
    ) rethrows {
        guard mediaType == .text, size.isFinite, size > 0 else { return }
        var style = textStyle ?? TextStyle()
        if scaleTrack?.isActive == true {
            guard style.fontSize.isFinite, style.fontSize > 0 else { return }
            setTextScale(size / style.fontSize, at: frame)
        } else {
            let staticScale = style.fontScale.isFinite && style.fontScale > 0 ? style.fontScale : TextStyle().fontScale
            style.fontSize = size / staticScale
            textStyle = style
            _ = try fitTextToContent(canvasWidth: canvasWidth, canvasHeight: canvasHeight, measure: measure)
        }
    }

    /// Removes size keyframes and sets the font size back to `size`.
    public mutating func resetTextSize(
        to size: Double,
        canvasWidth: Double,
        canvasHeight: Double,
        measure: TextMeasurer
    ) rethrows {
        guard mediaType == .text else { return }
        scaleTrack = nil
        try setTextSize(size, at: startFrame, canvasWidth: canvasWidth, canvasHeight: canvasHeight, measure: measure)
    }

    /// Keys an animated text's size at `frame` as `scale` times its font scale; static size is left alone.
    public mutating func setTextScale(_ scale: Double, at frame: Int) {
        guard mediaType == .text, scale.isFinite, scale > 0,
              scaleTrack?.isActive == true, contains(timelineFrame: frame) else { return }
        let baseScale = textStyle?.fontScale ?? TextStyle().fontScale
        guard baseScale.isFinite, baseScale > 0,
              transform.width.isFinite, transform.width > 0,
              transform.height.isFinite, transform.height > 0 else { return }
        let ratio = scale / baseScale
        upsertKeyframe(
            in: \.scaleTrack,
            frame: frame,
            value: AnimPair(a: transform.width * ratio, b: transform.height * ratio)
        )
    }

    /// How the clip composites over the layers below: inverted text always takes Difference.
    public var compositingBlendMode: BlendMode {
        mediaType == .text && textFillMode == .inverted ? .difference : (blendMode ?? .normal)
    }
}

extension TextFillMode {
    /// The style a reset returns to: footage text resets to the footage matte color.
    public var styleDefaults: TextStyle {
        var defaults = TextStyle()
        if self == .footage { defaults.color = Self.defaultFootageMatteColor }
        return defaults
    }

    /// The style the glyphs draw with: footage text draws a white stencil, inverted text a plain white shape.
    public func drawnStyle(_ style: TextStyle) -> TextStyle {
        var drawn = style
        switch self {
        case .color:
            return style
        case .footage:
            drawn.color = .init(r: 1, g: 1, b: 1, a: 1)
        case .inverted:
            drawn.color = .init(r: 1, g: 1, b: 1, a: 1)
            drawn.border.enabled = false
            drawn.shadow.enabled = false
            drawn.background.color.a = 0
            drawn.background.outlineColor.a = 0
        }
        return drawn
    }
}
