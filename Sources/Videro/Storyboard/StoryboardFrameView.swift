import SwiftUI
import WebKit

/// Timeline stills for the storyboard sheet, rendered once per frame and shared by every option on that frame.
@MainActor
@Observable
final class StoryboardStills {
    private static let capacity = 40

    private(set) var images: [Int: CGImage] = [:]
    private(set) var failed: Set<Int> = []
    @ObservationIgnored private var order: [Int] = []
    @ObservationIgnored private var inFlight: [Int: Task<Void, Never>] = [:]

    func load(frame: Int, timelineId: String, editor: EditorViewModel) {
        guard images[frame] == nil, inFlight[frame] == nil, !failed.contains(frame) else { return }
        inFlight[frame] = Task { [weak self, weak editor] in
            guard let editor else { return }
            do {
                let image = try await editor.storyboardStill(timelineId: timelineId, atFrame: frame)
                guard !Task.isCancelled else { return }
                self?.store(image, frame: frame)
            } catch {
                guard !Task.isCancelled else { return }
                Log.preview.warning("storyboard still failed frame=\(frame): \(Log.detail(error))")
                self?.failed.insert(frame)
            }
            self?.inFlight[frame] = nil
        }
    }

    func cancelAll() {
        inFlight.values.forEach { $0.cancel() }
        inFlight = [:]
    }

    private func store(_ image: CGImage, frame: Int) {
        images[frame] = image
        order.append(frame)
        if order.count > Self.capacity { images[order.removeFirst()] = nil }
    }
}

/// One option drawn as it would look: the timeline still, zoomed if asked, with the mockup overlay on top.
struct StoryboardFrameView: View {
    let image: CGImage?
    let failed: Bool
    let overlay: String
    let zoom: StoryboardZoom?
    let canvas: CGSize

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                AppTheme.Background.previewCanvasColor
                if let image {
                    still(image, size: geo.size)
                } else if failed {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                        .frame(width: geo.size.width, height: geo.size.height)
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: geo.size.width, height: geo.size.height)
                }
                if !overlay.isEmpty {
                    StoryboardOverlayView(html: overlay, canvas: canvas, zoom: geo.size.width / canvas.width)
                        .frame(width: geo.size.width, height: geo.size.height)
                }
            }
            .clipped()
        }
        .aspectRatio(canvas.width / canvas.height, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
    }

    private func still(_ image: CGImage, size: CGSize) -> some View {
        let scale = zoom?.scale ?? 1
        let offset = zoom?.offset(in: size) ?? .zero
        return Image(decorative: image, scale: 1)
            .resizable()
            .frame(width: size.width, height: size.height)
            .scaleEffect(scale, anchor: .topLeading)
            .offset(offset)
    }
}

/// Renders an option's static HTML mockup at canvas size, scaled to fit. Scripts are off and nothing loads.
struct StoryboardOverlayView: NSViewRepresentable {
    let html: String
    let canvas: CGSize
    let zoom: CGFloat

    final class Coordinator { var loadedDocument: String? }

    private final class InertWebView: WKWebView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        let webView = InertWebView(frame: .zero, configuration: configuration)
        webView.setValue(false, forKey: "drawsBackground")
        webView.underPageBackgroundColor = .clear
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let document = Self.document(html, canvas: canvas, zoom: zoom)
        guard context.coordinator.loadedDocument != document else { return }
        context.coordinator.loadedDocument = document
        webView.loadHTMLString(document, baseURL: nil)
    }

    // A CSS transform rather than pageZoom: WebKit clamps very small page zooms.
    static func document(_ html: String, canvas: CGSize, zoom: CGFloat) -> String {
        """
        <!doctype html><meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">\
        <style>html{margin:0;overflow:hidden;background:transparent}body{margin:0;position:relative;\
        width:\(Int(canvas.width))px;height:\(Int(canvas.height))px;overflow:hidden;transform:scale(\(zoom));\
        transform-origin:0 0;font-family:-apple-system,BlinkMacSystemFont,sans-serif}</style><body>\(html)</body>
        """
    }
}
