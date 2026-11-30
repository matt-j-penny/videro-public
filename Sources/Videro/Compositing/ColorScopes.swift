import CoreImage
import Foundation

/// Renders a frame onto VideroCore's scope grid and measures it there.
extension ColorScopes {
    static let context = CIContext(options: [
        .workingColorSpace: NSNull(), .outputColorSpace: NSNull(),
    ])

    static func measure(_ image: CIImage) -> Scopes? {
        let n = gridEdge
        let extent = image.extent
        guard extent.width > 0, extent.height > 0, extent.width.isFinite, extent.height.isFinite else {
            return nil
        }
        let scaled = image
            .transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
            .transformed(by: CGAffineTransform(scaleX: CGFloat(n) / extent.width, y: CGFloat(n) / extent.height))
        var bytes = [UInt8](repeating: 0, count: n * n * 4)
        bytes.withUnsafeMutableBytes {
            context.render(scaled, toBitmap: $0.baseAddress!, rowBytes: n * 4,
                           bounds: CGRect(x: 0, y: 0, width: n, height: n),
                           format: .RGBA8, colorSpace: nil)
        }
        return measure(rgba: bytes)
    }
}
