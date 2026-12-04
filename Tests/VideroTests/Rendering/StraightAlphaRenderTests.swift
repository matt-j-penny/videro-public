import AVFoundation
import ImageIO
import Foundation
import Testing
@testable import Videro

@Suite("Compositor — straight alpha video")
@MainActor
struct StraightAlphaRenderTests {
    /// ProRes 4444 stores straight alpha. Quarter-alpha white over black must match opaque grey at a quarter,
    /// not darken as it does when the alpha is applied twice.
    @Test func translucentVideoBlendsLikeTheMatchingOpaqueGrey() async throws {
        let translucent = try await render(bgra: (255, 255, 255, 64))
        let opaque = try await render(bgra: (64, 64, 64, 255))

        #expect(opaque.r > 20)
        #expect(abs(translucent.r - opaque.r) <= 6)
    }

    @Test func translucentImageBlendsLikeTheMatchingOpaqueGrey() async throws {
        let translucent = try await renderImage(grey: 1, alpha: 0.25)
        let opaque = try await renderImage(grey: 0.25, alpha: 1)

        #expect(opaque.r > 20)
        #expect(abs(translucent.r - opaque.r) <= 6)
    }

    @Test func translucentTemplateBlendsLikeTheMatchingOpaqueGrey() async throws {
        let translucent = try await renderTemplate(background: "rgba(255, 255, 255, 0.25)")
        let opaque = try await renderTemplate(background: "rgb(64, 64, 64)")

        #expect(opaque.r > 20)
        #expect(abs(translucent.r - opaque.r) <= 6)
    }

    @Test func translucentLottieBlendsLikeTheMatchingOpaqueGrey() async throws {
        let translucent = try await renderLottie(color: "#ffffff", opacity: 25)
        let opaque = try await renderLottie(color: "#404040", opacity: 100)

        #expect(opaque.r > 20)
        #expect(abs(translucent.r - opaque.r) <= 6)
    }

    private func renderClip(_ type: ClipType, source: URL) async throws -> (r: Int, g: Int, b: Int) {
        let mediaRef = "alpha-\(UUID().uuidString)"
        let timeline = Fixtures.timeline(fps: 30, tracks: [
            Fixtures.videoTrack(clips: [Fixtures.clip(id: "alpha", mediaRef: mediaRef, mediaType: type, start: 0, duration: 30)]),
        ])
        return try await CompositorRenderTests.render(timeline, frame: 10, imageURLs: [mediaRef: source]).center
    }

    private func renderImage(grey: CGFloat, alpha: CGFloat) async throws -> (r: Int, g: Int, b: Int) {
        let size = CompositorFixtures.renderSize
        let context = try #require(CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(srgbRed: grey, green: grey, blue: grey, alpha: alpha))
        context.fill(CGRect(origin: .zero, size: size))
        let url = FileManager.default.temporaryDirectory.appending(path: "translucent-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        try #require(CGImageDestinationFinalize(destination))
        return try await renderClip(.image, source: url)
    }

    private func renderTemplate(background: String) async throws -> (r: Int, g: Int, b: Int) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "translucent-template-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let page = folder.appending(path: "index.html")
        try """
            <html><body style="margin:0"><div data-composition-id="main" data-width="320" data-height="180" data-duration="1"
            style="position:absolute;inset:0;background:\(background)"></div>
            <script>window.__timelines.main = { pause() {}, seek() {} };</script></body></html>
            """.write(to: page, atomically: true, encoding: .utf8)
        return try await renderClip(.template, source: page)
    }

    private func renderLottie(color: String, opacity: Int) async throws -> (r: Int, g: Int, b: Int) {
        let json = """
            {"v":"5.7.0","fr":30,"ip":0,"op":30,"w":320,"h":180,"nm":"t","ddd":0,"assets":[],"layers":[
            {"ddd":0,"ind":1,"ty":1,"nm":"fill","sr":1,"sw":320,"sh":180,"sc":"\(color)",
             "ks":{"o":{"a":0,"k":\(opacity)},"r":{"a":0,"k":0},"p":{"a":0,"k":[160,90,0]},"a":{"a":0,"k":[160,90,0]},"s":{"a":0,"k":[100,100,100]}},
             "ao":0,"ip":0,"op":30,"st":0,"bm":0}]}
            """
        let url = FileManager.default.temporaryDirectory.appending(path: "translucent-\(UUID().uuidString).json")
        try json.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        return try await renderClip(.lottie, source: url)
    }

    private func render(bgra: (UInt8, UInt8, UInt8, UInt8)) async throws -> (r: Int, g: Int, b: Int) {
        let source = try await writeVideo(bgra: bgra)
        defer { try? FileManager.default.removeItem(at: source) }
        let timeline = Fixtures.timeline(fps: 30, tracks: [
            Fixtures.videoTrack(clips: [Fixtures.clip(id: "alpha", mediaRef: "alpha", start: 0, duration: 30)]),
        ])
        return try await CompositorRenderTests.render(timeline, frame: 10, imageURLs: ["alpha": source]).center
    }

    private func writeVideo(bgra: (UInt8, UInt8, UInt8, UInt8)) async throws -> URL {
        let size = CompositorFixtures.renderSize
        let url = FileManager.default.temporaryDirectory.appending(path: "straight-alpha-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.proRes4444,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width),
            kCVPixelBufferHeightKey as String: Int(size.height),
        ])
        writer.add(input)
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA, nil, &buffer)
        let pixels = try #require(buffer)
        CVPixelBufferLockBaseAddress(pixels, [])
        let base = try #require(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self)
        for offset in stride(from: 0, to: CVPixelBufferGetDataSize(pixels), by: 4) {
            (base[offset], base[offset + 1], base[offset + 2], base[offset + 3]) = bgra
        }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        try #require(adaptor.append(pixels, withPresentationTime: .zero))
        try #require(adaptor.append(pixels, withPresentationTime: CMTime(value: 30, timescale: 30)))
        input.markAsFinished()
        await writer.finishWriting()
        try #require(writer.status == .completed)
        return url
    }
}
