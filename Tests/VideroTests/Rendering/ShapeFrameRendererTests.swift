import AVFoundation
import CoreImage
import Foundation
import Testing
@testable import Videro

@Suite("ShapeFrameRenderer")
struct ShapeFrameRendererTests {
    private let ctx = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
    private let canvas = CGSize(width: 400, height: 200)

    private func clip(_ shape: ClipShape, width: Double = 0.5, height: Double = 0.5) -> Clip {
        Clip(
            mediaRef: "", mediaType: .shape, sourceClipType: .shape, startFrame: 0, durationFrames: 30,
            transform: Transform(width: width, height: height), shape: shape
        )
    }

    /// RGBA at a top-left-origin pixel of the raster.
    private func pixel(_ image: CIImage, _ x: Int, _ y: Int) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: 4)
        let flippedY = Int(image.extent.height) - 1 - y
        ctx.render(image, toBitmap: &px, rowBytes: 4,
                   bounds: CGRect(x: x, y: flippedY, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        return px
    }

    @Test func rasterMatchesTheClipBoxInPixels() throws {
        let image = try #require(ShapeFrameRenderer.image(clip: clip(ClipShape()), frame: 0, renderSize: canvas))
        #expect(image.extent == CGRect(x: 0, y: 0, width: 200, height: 100))
        #expect(pixel(image, 0, 0) == [255, 255, 255, 255])
        #expect(pixel(image, 199, 99) == [255, 255, 255, 255])
    }

    @Test func ellipseAndRoundedCornersLeaveTheBoxCornersClear() throws {
        let fill = TextStyle.RGBA(r: 1, g: 0, b: 0, a: 1)
        let ellipse = try #require(ShapeFrameRenderer.image(
            clip: clip(ClipShape(kind: .ellipse, fillColor: fill)), frame: 0, renderSize: canvas))
        #expect(pixel(ellipse, 1, 1)[3] == 0)
        #expect(pixel(ellipse, 100, 50) == [255, 0, 0, 255])

        let pill = try #require(ShapeFrameRenderer.image(
            clip: clip(ClipShape(fillColor: fill, cornerRadius: 1)), frame: 0, renderSize: canvas))
        #expect(pixel(pill, 1, 1)[3] == 0)
        #expect(pixel(pill, 100, 1) == [255, 0, 0, 255])
    }

    @Test func strokeStaysInsideTheBoxAndScalesWithTheCanvas() throws {
        let shape = ClipShape(fillColor: nil, strokeColor: .init(r: 0, g: 0, b: 1, a: 1), strokeWidth: 54)
        let image = try #require(ShapeFrameRenderer.image(clip: clip(shape), frame: 0, renderSize: canvas))
        // 54px at 1080 is 10px on a 200px-tall canvas.
        #expect(pixel(image, 100, 4) == [0, 0, 255, 255])
        #expect(pixel(image, 100, 15)[3] == 0)
        #expect(pixel(image, 100, 50)[3] == 0)
    }

    @Test func animatedScaleResizesTheRaster() throws {
        var animated = clip(ClipShape())
        animated.scaleTrack = KeyframeTrack(keyframes: [
            Keyframe(frame: 0, value: AnimPair(a: 0.5, b: 0.5)),
            Keyframe(frame: 20, value: AnimPair(a: 1, b: 1)),
        ])
        let end = try #require(ShapeFrameRenderer.image(clip: animated, frame: 20, renderSize: canvas))
        #expect(end.extent.size == canvas)
    }

    @Test func nothingIsDrawnForAnInvisibleOrCollapsedShape() {
        #expect(ShapeFrameRenderer.image(clip: clip(ClipShape(fillColor: nil)), frame: 0, renderSize: canvas) == nil)
        #expect(ShapeFrameRenderer.image(clip: clip(ClipShape(), width: 0), frame: 0, renderSize: canvas) == nil)
    }

    @Test func compositorPlacesTheShapeAtItsBoxWithOpacity() throws {
        var placed = clip(ClipShape(fillColor: .init(r: 1, g: 1, b: 1, a: 1)), width: 0.5, height: 0.5)
        placed.transform.centerX = 0.75
        placed.transform.centerY = 0.25
        let instruction = CompositorInstruction(
            timeRange: CMTimeRange(start: .zero, duration: CMTime(value: 30, timescale: 30)),
            layers: [LayerPlan(source: .shape, clip: placed, natSize: canvas, preferredTransform: .identity)],
            renderSize: canvas,
            fps: 30
        )
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, Int(canvas.width), Int(canvas.height), kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferCGImageCompatibilityKey as String: true] as CFDictionary, &buffer)
        let output = try #require(buffer)
        FrameRenderer.render(
            instruction: instruction, sourceFrame: { _ in nil }, compositionTime: .zero,
            into: output, context: CustomVideoCompositor.ciContext
        )

        CVPixelBufferLockBaseAddress(output, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(output, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(output)).assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRow(output)
        func green(_ x: Int, _ y: Int) -> UInt8 { base[y * rowBytes + x * 4 + 1] }
        #expect(green(300, 50) > 250)
        #expect(green(100, 50) < 5)
        #expect(green(300, 150) < 5)
    }
}
