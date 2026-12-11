import Foundation

extension Clip {
    /// A shape's box aspect over the canvas aspect, the ratio uniform scaling keeps.
    /// Edits a shape clip's look, refusing a result that would draw nothing.
    public mutating func modifyShape(_ modify: (inout ClipShape) -> Void) {
        guard mediaType == .shape, var edited = shape else { return }
        modify(&edited)
        guard edited.isVisible else { return }
        shape = edited
    }

    public var shapeBoxAspect: Double? {
        guard mediaType == .shape, transform.width > 0, transform.height > 0 else { return nil }
        return transform.width / transform.height
    }
}

/// The drawn look of a shape clip; the clip's transform is its bounding box.
public struct ClipShape: Codable, Sendable, Equatable, Hashable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case rectangle
        case ellipse
        /// A bar along the box's width; the box height is its thickness.
        case line

        public var displayName: String {
            switch self {
            case .rectangle: L10n.key("Rectangle")
            case .ellipse: L10n.key("Ellipse")
            case .line: L10n.key("Line")
            }
        }
    }

    public static let maxStrokeWidth: Double = 200
    public static let defaultFillColor = TextStyle.RGBA(r: 1, g: 1, b: 1, a: 1)

    public var kind: Kind
    /// nil draws no fill.
    public var fillColor: TextStyle.RGBA?
    /// nil draws no stroke.
    public var strokeColor: TextStyle.RGBA?
    /// 1080p canvas pixels, drawn inside the box.
    public var strokeWidth: Double
    /// 0 square … 1 fully rounded ends; ignored by ellipses.
    public var cornerRadius: Double

    public init(
        kind: Kind = .rectangle,
        fillColor: TextStyle.RGBA? = ClipShape.defaultFillColor,
        strokeColor: TextStyle.RGBA? = nil,
        strokeWidth: Double = 0,
        cornerRadius: Double = 0
    ) {
        self.kind = kind
        self.fillColor = fillColor
        self.strokeColor = strokeColor
        self.strokeWidth = strokeWidth
        self.cornerRadius = cornerRadius
    }

    /// Changes the drawn shape, dropping the settings the new kind does not draw.
    public mutating func setKind(_ kind: Kind) {
        self.kind = kind
        if kind == .ellipse { cornerRadius = 0 }
        if kind == .line {
            strokeColor = nil
            strokeWidth = 0
            if fillColor == nil { fillColor = ClipShape.defaultFillColor }
        }
    }

    public var drawsStroke: Bool {
        kind != .line && strokeColor != nil && strokeWidth > 0
    }

    public var isVisible: Bool {
        (fillColor?.a ?? 0) > 0 || (drawsStroke && (strokeColor?.a ?? 0) > 0)
    }

    /// Default bounding box for a new shape, in normalized canvas space.
    public static func defaultTransform(kind: Kind, canvasWidth: Double, canvasHeight: Double) -> Transform {
        guard canvasWidth > 0, canvasHeight > 0 else { return Transform() }
        var transform = Transform()
        switch kind {
        case .rectangle:
            transform.width = 0.4
            transform.height = 0.3
        case .ellipse:
            let side = min(canvasWidth, canvasHeight) * 0.3
            transform.width = side / canvasWidth
            transform.height = side / canvasHeight
        case .line:
            transform.width = 0.4
            transform.height = 8 / TextLayout.referenceCanvasHeight
        }
        return transform
    }

    /// Bounding box of a line between two normalized canvas points; nil when they coincide.
    public static func lineTransform(
        from: (x: Double, y: Double),
        to: (x: Double, y: Double),
        thickness: Double,
        canvasWidth: Double,
        canvasHeight: Double
    ) -> Transform? {
        guard canvasWidth > 0, canvasHeight > 0 else { return nil }
        let dx = (to.x - from.x) * canvasWidth
        let dy = (to.y - from.y) * canvasHeight
        let length = (dx * dx + dy * dy).squareRoot()
        guard length.isFinite, length > 0, thickness.isFinite, thickness > 0 else { return nil }
        return Transform(
            centerX: (from.x + to.x) / 2,
            centerY: (from.y + to.y) / 2,
            width: length / canvasWidth,
            height: thickness / TextLayout.referenceCanvasHeight,
            rotation: atan2(dy, dx) * 180 / .pi
        )
    }
}
