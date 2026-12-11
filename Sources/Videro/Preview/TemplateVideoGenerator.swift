import AVFoundation
import AppKit
import CryptoKit
import WebKit

/// Renders a HyperFrames template page to a cached alpha ProRes 4444 .mov, keyed by the page's content,
/// so editing a page's text or settings renders it again.
@MainActor
enum TemplateVideoGenerator {
    nonisolated static let cache = DiskCache(named: "TemplateVideos")

    /// The final frame is held out to here so a clip can run past the animation, as Lottie clips do.
    private static let holdTailSeconds: Double = 1800
    private static let maxDimension = 4096
    private static let readyTimeout: Duration = .seconds(20)
    private static let snapshotTimeout: Duration = .seconds(10)
    private static let renderGate = AsyncSemaphore(value: 2)
    private static var renders: [String: Task<URL, Error>] = [:]

    enum RenderError: LocalizedError {
        case templateMissing(String)
        case pageOutsideFolder
        case notReady
        case snapshotFailed
        case writeFailed

        var errorDescription: String? {
            switch self {
            case .templateMissing(let id): "template \(id) is not in the library"
            case .pageOutsideFolder: "the template page is outside its folder"
            case .notReady: "the template page never registered a timeline"
            case .snapshotFailed: "could not capture a template frame"
            case .writeFailed: "could not write the template video"
            }
        }
    }

    /// The rendered video of `html`. `fileURL` is the page's file, whose folder serves pages from no library template.
    static func video(page html: String, fileURL: URL) async throws -> URL {
        let key = cacheKey(html, fileURL: fileURL)
        if let running = renders[key] { return try await running.value }
        let output = outputURL(forKey: key)
        let task = Task<URL, Error> {
            if await TemplatePageFile.isRendered(output) { return output }
            try await renderGate.wait()
            defer { Task { await renderGate.signal() } }
            try await render(TemplatePage(html: html), fileURL: fileURL, to: output)
            return output
        }
        renders[key] = task
        defer { renders[key] = nil }
        do {
            return try await task.value
        } catch {
            Log.preview.error("template render failed file=\(fileURL.lastPathComponent): \(Log.detail(error))")
            throw error
        }
    }

    /// The rendered video of `html` if it is already on disk, without rendering it.
    static func renderedVideo(page html: String, fileURL: URL) async -> URL? {
        let output = outputURL(forKey: cacheKey(html, fileURL: fileURL))
        return await TemplatePageFile.isRendered(output) ? output : nil
    }

    /// Frames of the page at each of `seconds`, without rendering the whole video.
    static func frames(page html: String, fileURL: URL, at seconds: [Double]) async throws -> [CGImage] {
        let page = TemplatePage(html: html)
        let stage = try await Stage.load(page, fileURL: fileURL)
        defer { stage.close() }
        var images: [CGImage] = []
        for time in seconds {
            try await stage.seek(to: time)
            images.append(try await stage.snapshot())
        }
        return images
    }

    private static func render(_ page: TemplatePage, fileURL: URL, to output: URL) async throws {
        let stage = try await Stage.load(page, fileURL: fileURL)
        defer { stage.close() }
        let size = CGSize(width: stage.pixelWidth, height: stage.pixelHeight)
        try await TemplatePageFile.createFolder(cache.directory)
        let temp = cache.directory.appendingPathComponent(".writing-\(UUID().uuidString).mov")
        do {
            let writer = try MovieWriter(url: temp, size: size)
            let fps = Double(page.fps)
            let frameCount = max(1, Int((page.durationSeconds * fps).rounded()))
            var last: CGImage?
            for index in 0..<frameCount {
                let seconds = Double(index) / fps
                try await stage.seek(to: seconds)
                let image = try await stage.snapshot()
                try await writer.append(image, at: seconds)
                last = image
            }
            if let last { try await writer.append(last, at: max(holdTailSeconds, page.durationSeconds + 1)) }
            try await writer.finish()
            try await TemplatePageFile.install(temp, at: output)
        } catch {
            await TemplatePageFile.remove(temp)
            throw error
        }
    }

    /// The folder that serves a page's scripts, sounds and assets, and the page's address inside it:
    /// its library template's, or for a page from no template, the folder of its own file.
    static func location(of page: TemplatePage, fileURL: URL) async throws -> (root: URL, page: URL) {
        guard let id = page.templateId else { return (fileURL.deletingLastPathComponent(), fileURL) }
        let library = try await MotionTemplateCatalog.shared.load()
        guard let template = library.template(id: id) else { throw RenderError.templateMissing(id) }
        return (library.root(for: template), library.pageURL(for: template))
    }

    private static func outputURL(forKey key: String) -> URL {
        cache.directory.appendingPathComponent("\(key).mov")
    }

    /// A page from no library template also depends on the folder it sits in.
    private static func cacheKey(_ html: String, fileURL: URL) -> String {
        let folder = TemplatePage(html: html).templateId == nil ? fileURL.deletingLastPathComponent().path : ""
        return SHA256.hash(data: Data((folder + "\n" + html).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// An offscreen web view holding one template page at its canvas size.
    @MainActor
    private final class Stage {
        /// Clears the stand-in backdrop and hides placeholder footage, so the graphic plays over the clips beneath.
        static let overlayScript = """
            const style = document.createElement('style');
            style.textContent = `html, body, [data-composition-id] { background: transparent !important; }
              [src*="\(TemplatePage.footagePlaceholderMarker)"], [poster*="\(TemplatePage.footagePlaceholderMarker)"] { visibility: hidden !important; }`;
            document.head.appendChild(style);
            window.__videroOverlayReady = true;
            """

        let webView: WKWebView
        let window: NSWindow
        let canvas: CGSize
        let isOverlay: Bool
        let pixelWidth: Int
        let pixelHeight: Int

        private init(webView: WKWebView, window: NSWindow, canvas: CGSize, isOverlay: Bool) {
            self.webView = webView
            self.window = window
            self.canvas = canvas
            self.isOverlay = isOverlay
            pixelWidth = Self.even(Int(canvas.width))
            pixelHeight = Self.even(Int(canvas.height))
        }

        static func load(_ page: TemplatePage, fileURL: URL) async throws -> Stage {
            let (root, address) = try await TemplateVideoGenerator.location(of: page, fileURL: fileURL)
            let canvas = CGSize(
                width: min(page.width, TemplateVideoGenerator.maxDimension),
                height: min(page.height, TemplateVideoGenerator.maxDimension)
            )

            let configuration = WKWebViewConfiguration()
            configuration.mediaTypesRequiringUserActionForPlayback = []
            // The HyperFrames player creates this registry; some templates write to it without checking.
            configuration.userContentController.addUserScript(
                WKUserScript(source: "window.__timelines = window.__timelines || {};", injectionTime: .atDocumentStart, forMainFrameOnly: true)
            )
            if page.isOverlay {
                configuration.userContentController.addUserScript(
                    WKUserScript(source: Self.overlayScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
                )
            }
            let handler = TemplateSchemeHandler(root: root, page: address, html: page.html)
            configuration.setURLSchemeHandler(handler, forURLScheme: TemplateSchemeHandler.scheme)
            guard let url = handler.url(for: address) else { throw RenderError.pageOutsideFolder }

            let webView = WKWebView(frame: CGRect(origin: .zero, size: canvas), configuration: configuration)
            // No public API turns off the white page backing; the video needs the transparency behind it.
            webView.setValue(false, forKey: "drawsBackground")
            // WebKit paints only views in a window; this one sits far off every screen.
            let window = NSWindow(
                contentRect: CGRect(origin: CGPoint(x: -100_000, y: -100_000), size: canvas),
                styleMask: .borderless, backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.isExcludedFromWindowsMenu = true
            window.collectionBehavior = [.transient, .ignoresCycle]
            window.backgroundColor = .clear
            window.isOpaque = false
            window.contentView = webView
            window.orderBack(nil)
            webView.load(URLRequest(url: url))

            let stage = Stage(webView: webView, window: window, canvas: canvas, isOverlay: page.isOverlay)
            do {
                try await stage.waitUntilReady()
            } catch {
                stage.close()
                throw error
            }
            return stage
        }

        func close() {
            webView.stopLoading()
            window.orderOut(nil)
            window.contentView = nil
        }

        private func waitUntilReady() async throws {
            let deadline = ContinuousClock.now + TemplateVideoGenerator.readyTimeout
            while true {
                // Check once after the deadline in case WebKit or the main actor delayed the previous reply.
                let isFinalCheck = ContinuousClock.now >= deadline
                try Task.checkCancellation()
                let ready = try? await webView.evaluateJavaScript(
                    """
                    document.readyState !== 'loading'
                      && (!!window.__player || Object.keys(window.__timelines || {}).length > 0)
                      && (!\(isOverlay) || window.__videroOverlayReady === true)
                    """
                ) as? Bool
                if ready == true {
                    _ = try? await webView.callAsyncJavaScript("await document.fonts.ready; return true;", contentWorld: .page)
                    return
                }
                if isFinalCheck { throw RenderError.notReady }
                try await Task.sleep(for: .milliseconds(100))
            }
        }

        /// Puts every timeline at `seconds`, as the preview's player would show it.
        func seek(to seconds: Double) async throws {
            _ = try await webView.callAsyncJavaScript(
                """
                var player = window.__player;
                if (player && player.seek) {
                  if (player.pause) player.pause();
                  player.seek(time);
                } else {
                  var timelines = window.__timelines || {};
                  Object.keys(timelines).forEach(function (id) {
                    var timeline = timelines[id];
                    if (timeline.pause) timeline.pause();
                    timeline.seek(time, false);
                  });
                }
                return true;
                """,
                arguments: ["time": seconds],
                contentWorld: .page
            )
        }

        func snapshot() async throws -> CGImage {
            let configuration = WKSnapshotConfiguration()
            configuration.rect = CGRect(origin: .zero, size: canvas)
            configuration.afterScreenUpdates = true
            let result = SnapshotResult()
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let timeout = Task { @MainActor in
                    try? await Task.sleep(for: TemplateVideoGenerator.snapshotTimeout)
                    guard result.claim() else { return }
                    continuation.resume(throwing: RenderError.snapshotFailed)
                }
                webView.takeSnapshot(with: configuration) { image, _ in
                    MainActor.assumeIsolated {
                        guard result.claim() else { return }
                        timeout.cancel()
                        result.image = image
                        continuation.resume()
                    }
                }
            }
            guard let cgImage = result.image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                throw RenderError.snapshotFailed
            }
            return cgImage
        }

        private static func even(_ value: Int) -> Int {
            max(2, value - value % 2)
        }
    }

    /// A snapshot's image, claimed once by whichever of the snapshot and its timeout finishes first.
    @MainActor
    private final class SnapshotResult {
        var image: NSImage?
        private var claimed = false

        func claim() -> Bool {
            guard !claimed else { return false }
            claimed = true
            return true
        }
    }

    // ponytail: frames are drawn and appended on the main actor, as Lottie's are; move to a writer actor if renders hitch playback.
    @MainActor
    private final class MovieWriter {
        private let writer: AVAssetWriter
        private let input: AVAssetWriterInput
        private let adaptor: AVAssetWriterInputPixelBufferAdaptor
        private let size: CGSize

        init(url: URL, size: CGSize) throws {
            self.size = size
            writer = try AVAssetWriter(outputURL: url, fileType: .mov)
            input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.proRes4444,
                AVVideoWidthKey: Int(size.width),
                AVVideoHeightKey: Int(size.height),
            ])
            input.expectsMediaDataInRealTime = false
            adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(size.width),
                kCVPixelBufferHeightKey as String: Int(size.height),
                kCVPixelBufferCGImageCompatibilityKey as String: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            ])
            writer.add(input)
            guard writer.startWriting() else { throw writer.error ?? RenderError.writeFailed }
            writer.startSession(atSourceTime: .zero)
        }

        func append(_ image: CGImage, at seconds: Double) async throws {
            guard let pool = adaptor.pixelBufferPool else { throw writer.error ?? RenderError.writeFailed }
            var bufferOut: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &bufferOut) == kCVReturnSuccess, let buffer = bufferOut else {
                throw RenderError.writeFailed
            }
            try draw(image, into: buffer)
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            guard adaptor.append(buffer, withPresentationTime: CMTimeMakeWithSeconds(seconds, preferredTimescale: 600)) else {
                throw writer.error ?? RenderError.writeFailed
            }
        }

        func finish() async throws {
            input.markAsFinished()
            await writer.finishWriting()
            guard writer.status == .completed else { throw writer.error ?? RenderError.writeFailed }
        }

        private func draw(_ image: CGImage, into buffer: CVPixelBuffer) throws {
            CVPixelBufferLockBaseAddress(buffer, [])
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            guard let context = CGContext(
                data: CVPixelBufferGetBaseAddress(buffer),
                width: Int(size.width),
                height: Int(size.height),
                bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ) else { throw RenderError.writeFailed }
            CVBufferSetAttachment(buffer, kCVImageBufferCGColorSpaceKey, colorSpace, .shouldPropagate)
            let rect = CGRect(origin: .zero, size: size)
            context.clear(rect)
            context.draw(image, in: rect)
            StraightAlphaFrame.unpremultiply(buffer)
        }
    }
}

/// File work for template pages and their renders, off the main actor.
enum TemplatePageFile {
    @concurrent
    static func read(_ url: URL) async throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    /// Marks a render used when present: macOS doesn't update access dates on read, and the launch trim evicts by them.
    @concurrent
    static func isRendered(_ url: URL) async -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        var values = URLResourceValues()
        values.contentAccessDate = .now
        var marked = url
        try? marked.setResourceValues(values)
        return true
    }

    /// The cache folder can be deleted while Videro runs, and the movie writer can't create it.
    @concurrent
    static func createFolder(_ url: URL) async throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    @concurrent
    static func install(_ temp: URL, at output: URL) async throws {
        let fileManager = FileManager.default
        guard !fileManager.fileExists(atPath: output.path) else {
            try? fileManager.removeItem(at: temp)
            return
        }
        try fileManager.moveItem(at: temp, to: output)
    }

    @concurrent
    static func remove(_ url: URL) async {
        try? FileManager.default.removeItem(at: url)
    }
}
