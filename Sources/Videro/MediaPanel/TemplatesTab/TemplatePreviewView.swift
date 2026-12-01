import SwiftUI
import WebKit

/// Plays a bundled template page on a loop, scaled to fit.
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
        configuration.userContentController.addUserScript(
            WKUserScript(source: Self.autoplay, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        )
        let webView = passesClicksThrough
            ? ClickThroughWebView(frame: .zero, configuration: configuration)
            : WKWebView(frame: .zero, configuration: configuration)
        webView.pageZoom = zoom
        webView.loadFileURL(pageURL, allowingReadAccessTo: readAccessURL)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {}
}

/// A playing preview inside a tile; clicks go to the tile underneath.
private final class ClickThroughWebView: WKWebView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
