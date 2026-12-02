import Foundation

extension EditorViewModel {

    /// Places a clip in a layout slot and clears the transform keyframes that would override it. Callers own the undo step.
    func applyLayoutPlacement(
        clipId: String,
        in rect: LayoutRect,
        fit: LayoutFit,
        anchorX: Double = 0.5,
        anchorY: Double = 0.5
    ) {
        timeline.applyLayoutPlacement(clipId: clipId, in: rect, fit: fit, anchorX: anchorX, anchorY: anchorY, sourceDimensions: sourceDimensions(for:))
    }

    func layoutPlacement(
        for clip: Clip,
        in rect: LayoutRect,
        fit: LayoutFit,
        anchorX: Double = 0.5,
        anchorY: Double = 0.5
    ) -> (transform: Transform, crop: Crop) {
        timeline.layoutPlacement(for: clip, in: rect, fit: fit, anchorX: anchorX, anchorY: anchorY, sourceDimensions: sourceDimensions(for:))
    }
}
