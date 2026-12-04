import Accelerate
import CoreVideo

/// Videro's rendered alpha videos store straight alpha, as ProRes 4444 is decoded and Core Image reads it.
/// Core Graphics only draws premultiplied, so each drawn frame is converted before it is written.
enum StraightAlphaFrame {
    /// Converts a locked, premultiplied 32BGRA buffer to straight alpha in place.
    static func unpremultiply(_ buffer: CVPixelBuffer) {
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        var image = vImage_Buffer(
            data: base,
            height: vImagePixelCount(CVPixelBufferGetHeight(buffer)),
            width: vImagePixelCount(CVPixelBufferGetWidth(buffer)),
            rowBytes: CVPixelBufferGetBytesPerRow(buffer)
        )
        // Alpha is the last byte in BGRA as in RGBA, so the RGBA routine applies.
        vImageUnpremultiplyData_RGBA8888(&image, &image, vImage_Flags(kvImageNoFlags))
    }
}
