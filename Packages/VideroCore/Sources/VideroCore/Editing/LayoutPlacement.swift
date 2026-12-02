import Foundation

public typealias SourceDimensions = (Clip) -> (width: Int, height: Int)?

extension Timeline {
    /// The crop that makes `clip`'s source match `target` pixel aspect, keeping the part `anchorX`/`anchorY` point at.
    public func cropFittingAspect(
        for clip: Clip, targetPixelAspect target: Double, anchorX: Double = 0.5, anchorY: Double = 0.5,
        sourceDimensions: SourceDimensions
    ) -> Crop {
        guard let dims = sourceDimensions(clip), target > 0 else { return Crop() }
        let sourceAspect = Double(dims.width) / Double(dims.height)
        if abs(sourceAspect - target) < 0.0001 { return Crop() }
        let ax = Swift.min(1, Swift.max(0, anchorX))
        let ay = Swift.min(1, Swift.max(0, anchorY))
        if sourceAspect > target {
            let total = 1 - target / sourceAspect
            let left = total * ax
            return Crop(left: left, top: 0, right: total - left, bottom: 0)
        } else {
            let total = 1 - sourceAspect / target
            let top = total * ay
            return Crop(left: 0, top: top, right: 0, bottom: total - top)
        }
    }

    /// Transform and crop that put `clip` in `rect`: filling it without stretching (cropped) or fitting inside it.
    public func layoutPlacement(
        for clip: Clip, in rect: LayoutRect, fit: LayoutFit, anchorX: Double = 0.5, anchorY: Double = 0.5,
        sourceDimensions: SourceDimensions
    ) -> (transform: Transform, crop: Crop) {
        let canvasAspect = Double(width) / Double(Swift.max(1, height))
        let slotPixelAspect = rect.h > 0 ? (rect.w / rect.h) * canvasAspect : canvasAspect

        switch fit {
        case .fill:
            let crop = cropFittingAspect(for: clip, targetPixelAspect: slotPixelAspect, anchorX: anchorX, anchorY: anchorY,
                                         sourceDimensions: sourceDimensions)
            let vw = crop.visibleWidthFraction
            let vh = crop.visibleHeightFraction
            guard vw > 0, vh > 0 else {
                return (Transform(topLeft: (rect.x, rect.y), width: rect.w, height: rect.h), crop)
            }
            let w = rect.w / vw
            let h = rect.h / vh
            return (Transform(topLeft: (rect.x - crop.left * w, rect.y - crop.top * h), width: w, height: h), crop)

        case .fit:
            guard let dims = sourceDimensions(clip), width > 0, height > 0 else {
                return (Transform(topLeft: (rect.x, rect.y), width: rect.w, height: rect.h), Crop())
            }
            let rel = (Double(dims.width) / Double(dims.height)) / (Double(width) / Double(height))
            guard rel > 0 else {
                return (Transform(topLeft: (rect.x, rect.y), width: rect.w, height: rect.h), Crop())
            }
            var drawW = rect.w
            var drawH = rect.h
            if rel * rect.h <= rect.w {
                drawH = rect.h
                drawW = rel * rect.h
            } else {
                drawW = rect.w
                drawH = rect.w / rel
            }
            let ax = Swift.min(1, Swift.max(0, anchorX))
            let ay = Swift.min(1, Swift.max(0, anchorY))
            return (Transform(topLeft: (rect.x + (rect.w - drawW) * ax, rect.y + (rect.h - drawH) * ay), width: drawW, height: drawH), Crop())
        }
    }

    /// Places a clip in a layout slot and clears the transform keyframes that would override it.
    public mutating func applyLayoutPlacement(
        clipId: String, in rect: LayoutRect, fit: LayoutFit, anchorX: Double = 0.5, anchorY: Double = 0.5,
        sourceDimensions: SourceDimensions
    ) {
        guard let clip = clip(id: clipId) else { return }
        let placement = layoutPlacement(for: clip, in: rect, fit: fit, anchorX: anchorX, anchorY: anchorY, sourceDimensions: sourceDimensions)
        modifyClip(id: clipId) {
            $0.transform = placement.transform
            $0.crop = placement.crop
            $0.positionTrack = nil
            $0.scaleTrack = nil
            $0.rotationTrack = nil
            $0.cropTrack = nil
        }
    }
}
