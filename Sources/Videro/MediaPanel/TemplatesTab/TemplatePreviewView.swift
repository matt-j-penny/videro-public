import SwiftUI
import WebKit

/// Plays a template page on a loop, scaled to fit, over a transparent background.
struct TemplatePreviewView: NSViewRepresentable {
    let pageURL: URL
    let readAccessURL: URL
    let zoom: CGFloat
    var passesClicksThrough = false

    // Templates register paused GSAP timelines on window.__timelines; runtime pages play through window.__player.
    private static let autoplay = """
        (function () {
          function play() {
            var player = window.__player, timelines = window.__timelines || {}, ids = Object.keys(timelines);
            if (!ids.length) { setTimeout(play, 150); return; }
            if (player) {
              player.seek(0);
              player.play();
              (function loop() {
                if (player.isPlaying()) { setTimeout(loop, 250); return; }
                setTimeout(function () { player.seek(0); player.play(); loop(); }, 1200);
              })();
              return;
            }
            ids.forEach(function (id) {
              var timeline = timelines[id];
              timeline.eventCallback("onComplete", function () {
                setTimeout(function () { timeline.restart(); }, 1200);
              });
              timeline.restart();
            });
          }
          play();
          document.querySelectorAll("video").forEach(function (video) {
            video.muted = true; video.loop = true; video.play();
          });
        })();
        """

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        // The HyperFrames player creates this registry; some templates write to it without checking.
        configuration.userContentController.addUserScript(
            WKUserScript(source: "window.__timelines = window.__timelines || {};", injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
        configuration.userContentController.addUserScript(
            WKUserScript(source: Self.autoplay, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        )
        let handler = TemplateSchemeHandler(root: readAccessURL)
        configuration.setURLSchemeHandler(handler, forURLScheme: TemplateSchemeHandler.scheme)
        let webView = passesClicksThrough
            ? ClickThroughWebView(frame: .zero, configuration: configuration)
            : WKWebView(frame: .zero, configuration: configuration)
        // No public API turns off the white page backing; transparent overlays need the canvas behind them.
        webView.setValue(false, forKey: "drawsBackground")
        webView.pageZoom = zoom
        if let url = handler.url(for: pageURL) { webView.load(URLRequest(url: url)) }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {}
}

/// A playing preview inside a tile; clicks go to the tile underneath.
private final class ClickThroughWebView: WKWebView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
