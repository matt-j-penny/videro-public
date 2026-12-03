import AppKit
import Foundation
import SwiftUI

extension Matte {
    enum Error: LocalizedError {
        case renderFailed, noProject
        var errorDescription: String? {
            switch self {
            case .renderFailed: "Couldn't render matte image."
            case .noProject: "Open a project before creating a matte."
            }
        }
    }

    static func png(hex: String, width: Int, height: Int) throws -> Data {
        guard let color = TextStyle.RGBA(hex: hex) else { throw Error.renderFailed }
        let (ew, eh) = even(width, height)
        guard let ctx = CGContext(
            data: nil, width: ew, height: eh, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw Error.renderFailed }
        ctx.setFillColor(red: CGFloat(color.r), green: CGFloat(color.g), blue: CGFloat(color.b), alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: ew, height: eh))
        guard let image = ctx.makeImage(), let data = ImageEncoder.encodePNG(image) else { throw Error.renderFailed }
        return data
    }
}

extension Color {
    var matteHex: String {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .black
        return String(format: "#%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }
}
