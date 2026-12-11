import AVFoundation
import AppKit
import Testing
@testable import Videro

@Suite("Template video rendering", .serialized)
@MainActor
struct TemplateVideoGeneratorTests {
    /// A 200×100 overlay: a backdrop and placeholder footage to drop, and a green box on the left that the
    /// timeline shows after half a second.
    private static let page = """
        <!doctype html><html><head><style>
        html, body { margin: 0; width: 200px; height: 100px; background: #1a1a2e; }
        #box { position: absolute; left: 0; top: 0; width: 100px; height: 100px; background: #00ff00; opacity: 0; }
        video { position: absolute; inset: 0; width: 200px; height: 100px; background: #ff0000; }
        </style></head><body>
        <div data-composition-id="main" data-width="200" data-height="100" data-duration="1" data-fps="10">
        <video poster="data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7#placeholder-video"></video>
        <div id="box"></div></div>
        <script>
        window.__timelines ||= {};
        window.__timelines.main = { pause() {}, seek(t) { document.getElementById('box').style.opacity = t >= 0.5 ? 1 : 0; } };
        </script></body></html>
        """

    private func writePage() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "template-render-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "index.html")
        try Self.page.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @Test func overlayFramesKeepTheGraphicAndDropTheBackdropAndFootage() async throws {
        let url = try writePage()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let frames = try await TemplateVideoGenerator.frames(page: Self.page, fileURL: url, at: [0, 0.75])

        #expect(try rgba(frames[0], x: 0.25, y: 0.5).a == 0)
        let box = try rgba(frames[1], x: 0.25, y: 0.5)
        #expect(box.a == 255 && box.g > 200 && box.r < 50)
        #expect(try rgba(frames[1], x: 0.75, y: 0.5).a == 0)
    }

    @Test func renderedVideoCarriesTheGraphicWithTransparency() async throws {
        let url = try writePage()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let video = try await TemplateVideoGenerator.video(page: Self.page, fileURL: url)
        defer { try? FileManager.default.removeItem(at: video) }

        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: video))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try await generator.image(at: CMTime(seconds: 0.8, preferredTimescale: 600)).image
        let box = try rgba(image, x: 0.25, y: 0.5)
        #expect(box.a > 240 && box.g > 200)
        #expect(try rgba(image, x: 0.75, y: 0.5).a < 10)
    }

    @Test func renderFolderIsRecreatedAfterItWasDeleted() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "template-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "TemplateVideos")

        try await TemplatePageFile.createFolder(folder)

        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory) && isDirectory.boolValue)
    }

    @Test func bundledOverlayTemplateRendersOnlyItsGraphic() async throws {
        let library = try await MotionTemplateCatalog.shared.load()
        let template = try #require(library.template(id: "lower-third-icon-glow-overlay"))
        let pageURL = library.pageURL(for: template)
        let html = TemplatePage.tagging(try String(contentsOf: pageURL, encoding: .utf8), templateId: template.id)

        let frame = try #require(try await TemplateVideoGenerator.frames(page: html, fileURL: pageURL, at: [2.5]).first)

        #expect(try rgba(frame, x: 0.02, y: 0.02).a == 0)
        #expect(try rgba(frame, x: 0.5, y: 0.5).a == 0)
        let samples = try stride(from: 0.05, to: 1, by: 0.05).flatMap { x in
            try stride(from: 0.05, to: 1, by: 0.05).map { y in try rgba(frame, x: x, y: y).a }
        }
        #expect(samples.contains { $0 > 200 })
    }

    private func rgba(_ image: CGImage, x: Double, y: Double) throws -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let px = Double(image.width) * x
        let py = Double(image.height) * (1 - y)
        context.draw(image, in: CGRect(x: -px, y: -py, width: Double(image.width), height: Double(image.height)))
        return (pixel[0], pixel[1], pixel[2], pixel[3])
    }
}
