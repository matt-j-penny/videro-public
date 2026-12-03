import Foundation

extension TextStyle {
    public static let fontSizeRange = 12.0...300
    public static let trackingRange = -20.0...100
    public static let lineSpacingRange = -100.0...300
    public static let blurRange = 0.0...100
    public static let outlineWidthRange = 0.0...40
    public static let shadowOffsetRange = -200.0...200
    public static let shadowBlurRange = 0.0...100
    public static let backgroundPaddingRange = 0.0...300
    public static let backgroundCenterRange = -500.0...500
    public static let cornerRadiusRange = 0.0...300
    public static let colorOpacityRange = 0.0...1
}

/// One value the text inspector edits on a TextStyle, with the range it accepts and whether it resizes the box.
public enum TextStyleField: String, CaseIterable, Codable, Sendable {
    case fontName, bold, italic, underline, strikethrough, overline
    case fontSize, widthScale, heightScale, tracking, lineSpacing, fontCase, alignment, color, blur
    case outlineEnabled, outlineColor, outlineWidth
    case shadowEnabled, shadowColor, shadowOpacity, shadowOffsetX, shadowOffsetY, shadowBlur
    case backgroundEnabled, backgroundColor, backgroundOpacity, backgroundPaddingX, backgroundPaddingY
    case backgroundOffsetX, backgroundOffsetY, backgroundCornerRadius, backgroundOutlineColor, backgroundOutlineWidth

    public enum Kind: String, Codable, Sendable {
        case number, flag, color, font, fontCase, alignment
    }

    public static let outlineGroup: [TextStyleField] = [.outlineEnabled, .outlineColor, .outlineWidth]
    public static let shadowGroup: [TextStyleField] = [
        .shadowEnabled, .shadowColor, .shadowOpacity, .shadowOffsetX, .shadowOffsetY, .shadowBlur,
    ]
    public static let backgroundGroup: [TextStyleField] = [
        .backgroundEnabled, .backgroundColor, .backgroundOpacity, .backgroundPaddingX, .backgroundPaddingY,
        .backgroundOffsetX, .backgroundOffsetY, .backgroundCornerRadius, .backgroundOutlineColor, .backgroundOutlineWidth,
    ]
    public static let traits: [TextStyleField] = [.bold, .italic, .underline, .strikethrough, .overline]

    public var kind: Kind {
        switch self {
        case .fontName: .font
        case .fontCase: .fontCase
        case .alignment: .alignment
        case .bold, .italic, .underline, .strikethrough, .overline, .outlineEnabled, .shadowEnabled, .backgroundEnabled: .flag
        case .color, .outlineColor, .shadowColor, .backgroundColor, .backgroundOutlineColor: .color
        default: .number
        }
    }

    public var range: ClosedRange<Double>? {
        switch self {
        case .fontSize: TextStyle.fontSizeRange
        case .widthScale, .heightScale: TextStyle.axisScaleRange
        case .tracking: TextStyle.trackingRange
        case .lineSpacing: TextStyle.lineSpacingRange
        case .blur: TextStyle.blurRange
        case .outlineWidth, .backgroundOutlineWidth: TextStyle.outlineWidthRange
        case .shadowOffsetX, .shadowOffsetY: TextStyle.shadowOffsetRange
        case .shadowBlur: TextStyle.shadowBlurRange
        case .shadowOpacity, .backgroundOpacity: TextStyle.colorOpacityRange
        case .backgroundPaddingX, .backgroundPaddingY: TextStyle.backgroundPaddingRange
        case .backgroundOffsetX, .backgroundOffsetY: TextStyle.backgroundCenterRange
        case .backgroundCornerRadius: TextStyle.cornerRadiusRange
        default: nil
        }
    }

    /// Whether a change refits the text box to its content.
    public var affectsLayout: Bool {
        switch self {
        case .fontName, .bold, .italic, .fontSize, .widthScale, .heightScale, .tracking, .lineSpacing, .fontCase,
             .outlineEnabled, .outlineWidth, .shadowEnabled, .shadowOffsetX, .shadowOffsetY, .shadowBlur,
             .backgroundEnabled, .backgroundPaddingX, .backgroundPaddingY:
            true
        default:
            false
        }
    }

    /// Shadow and background colors take only RGB; their alpha is the separate opacity field.
    public var preservesOpacity: Bool { self == .shadowColor || self == .backgroundColor }

    public func value(in style: TextStyle) -> TextStyleFieldValue {
        switch self {
        case .fontName: .text(style.fontName)
        case .fontCase: .text(style.fontCase.rawValue)
        case .alignment: .text(style.alignment.rawValue)
        case .bold: .flag(style.isBold)
        case .italic: .flag(style.isItalic)
        case .underline: .flag(style.isUnderlined)
        case .strikethrough: .flag(style.isStruckThrough)
        case .overline: .flag(style.isOverlined)
        case .outlineEnabled: .flag(style.border.enabled)
        case .shadowEnabled: .flag(style.shadow.enabled)
        case .backgroundEnabled: .flag(style.background.enabled)
        case .color: .color(style.color)
        case .outlineColor: .color(style.border.color)
        case .shadowColor: .color(style.shadow.color)
        case .backgroundColor: .color(style.background.color)
        case .backgroundOutlineColor: .color(style.background.outlineColor)
        default: .number(style[keyPath: numberKeyPath!])
        }
    }

    /// Writes `value`, refusing a value of the wrong kind or outside the field's range.
    public func write(_ value: TextStyleFieldValue, to style: inout TextStyle) throws(TextStyleFieldError) {
        switch (kind, value) {
        case (.number, .number(let number)):
            guard number.isFinite, range?.contains(number) ?? true else { throw .outOfRange(self) }
            style[keyPath: numberKeyPath!] = number
        case (.flag, .flag(let flag)):
            style[keyPath: flagKeyPath!] = flag
        case (.color, .color(let color)):
            guard [color.r, color.g, color.b, color.a].allSatisfy({ $0.isFinite && (0...1).contains($0) }) else {
                throw .outOfRange(self)
            }
            if preservesOpacity {
                style[keyPath: colorKeyPath!].setRGB(from: color)
            } else {
                style[keyPath: colorKeyPath!] = color
            }
        case (.font, .text(let name)):
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw .outOfRange(self) }
            style.fontName = name
        case (.fontCase, .text(let raw)):
            guard let fontCase = TextStyle.FontCase(rawValue: raw) else { throw .outOfRange(self) }
            style.fontCase = fontCase
        case (.alignment, .text(let raw)):
            guard let alignment = TextStyle.Alignment(rawValue: raw) else { throw .outOfRange(self) }
            style.alignment = alignment
        default:
            throw .wrongKind(self)
        }
    }

    /// Puts the field back to its value in `defaults`; colors that take only RGB keep their opacity.
    public func reset(_ style: inout TextStyle, to defaults: TextStyle) {
        if preservesOpacity {
            style[keyPath: colorKeyPath!].setRGB(from: defaults[keyPath: colorKeyPath!])
        } else {
            try? write(value(in: defaults), to: &style)
        }
    }

    private var numberKeyPath: WritableKeyPath<TextStyle, Double>? {
        switch self {
        case .fontSize: \.fontSize
        case .widthScale: \.widthScale
        case .heightScale: \.heightScale
        case .tracking: \.tracking
        case .lineSpacing: \.lineSpacing
        case .blur: \.blur
        case .outlineWidth: \.border.width
        case .shadowOpacity: \.shadow.color.a
        case .shadowOffsetX: \.shadow.offsetX
        case .shadowOffsetY: \.shadow.offsetY
        case .shadowBlur: \.shadow.blur
        case .backgroundOpacity: \.background.color.a
        case .backgroundPaddingX: \.background.paddingX
        case .backgroundPaddingY: \.background.paddingY
        case .backgroundOffsetX: \.background.offsetX
        case .backgroundOffsetY: \.background.offsetY
        case .backgroundCornerRadius: \.background.cornerRadius
        case .backgroundOutlineWidth: \.background.outlineWidth
        default: nil
        }
    }

    private var flagKeyPath: WritableKeyPath<TextStyle, Bool>? {
        switch self {
        case .bold: \.isBold
        case .italic: \.isItalic
        case .underline: \.isUnderlined
        case .strikethrough: \.isStruckThrough
        case .overline: \.isOverlined
        case .outlineEnabled: \.border.enabled
        case .shadowEnabled: \.shadow.enabled
        case .backgroundEnabled: \.background.enabled
        default: nil
        }
    }

    private var colorKeyPath: WritableKeyPath<TextStyle, TextStyle.RGBA>? {
        switch self {
        case .color: \.color
        case .outlineColor: \.border.color
        case .shadowColor: \.shadow.color
        case .backgroundColor: \.background.color
        case .backgroundOutlineColor: \.background.outlineColor
        default: nil
        }
    }
}

// Without it a `[TextStyleField: …]` dictionary encodes as a key-value array rather than a JSON object.
extension TextStyleField: CodingKeyRepresentable {}

/// A text style field's value: a JSON number, boolean, string or `{r, g, b, a}` color.
public enum TextStyleFieldValue: Codable, Sendable, Equatable {
    case number(Double)
    case flag(Bool)
    case text(String)
    case color(TextStyle.RGBA)

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let flag = try? c.decode(Bool.self) { self = .flag(flag) }
        else if let number = try? c.decode(Double.self) { self = .number(number) }
        else if let text = try? c.decode(String.self) { self = .text(text) }
        else { self = .color(try c.decode(TextStyle.RGBA.self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .number(let number): try c.encode(number)
        case .flag(let flag): try c.encode(flag)
        case .text(let text): try c.encode(text)
        case .color(let color): try c.encode(color)
        }
    }
}

public enum TextStyleFieldError: Error, Equatable {
    case wrongKind(TextStyleField)
    case outOfRange(TextStyleField)
}
