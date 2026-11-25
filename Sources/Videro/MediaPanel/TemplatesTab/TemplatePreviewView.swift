import SwiftUI
import WebKit

/// Plays a bundled template page on a loop, scaled to fit.
struct TemplatePreviewView: NSViewRepresentable {
    let pageURL: URL
    let readAccessURL: URL
    let zoom: CGFloat

    // Templates register paused GSAP timelines on window.__timelines.
    private static let autoplay = """
        (function () {
          function play() {
            var timelines = window.__timelines || {}, ids = Object.keys(timelines);
            if (!ids.length) { setTimeout(play, 150); return; }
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
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.pageZoom = zoom
        webView.loadFileURL(pageURL, allowingReadAccessTo: readAccessURL)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {}
}
