import Foundation
import Testing
@testable import Videro

@Suite("Template renders in the preview build")
@MainActor
struct TemplateRenderWaitTests {
    private static let page = """
        <html><body style="margin:0"><div data-composition-id="main" data-width="64" data-height="36" data-duration="0.2"
        data-fps="10" style="position:absolute;inset:0;background:#0f0"></div>
        <script>window.__timelines.main = { pause() {}, seek() {} };</script></body></html>
        """

    private func writePage() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "template-wait-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "index.html")
        try Self.page.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func build(_ pageURL: URL, mediaRef: String, templateRenders: CompositionBuilder.TemplateRenders) async throws -> CompositionResult {
        let timeline = Fixtures.timeline(fps: 30, tracks: [
            Fixtures.videoTrack(clips: [Fixtures.clip(id: "graphic", mediaRef: mediaRef, mediaType: .template, start: 0, duration: 30)]),
        ])
        return try await CompositionBuilder.build(
            timeline: timeline,
            resolveURL: { $0 == mediaRef ? pageURL : nil },
            renderSize: CGSize(width: 64, height: 36),
            templateRenders: templateRenders
        )
    }

    private func hasGraphicTrack(_ result: CompositionResult) -> Bool {
        result.trackMappings.contains {
            if case .timeline(_, let ids) = $0.kind { return ids?.contains("graphic") == true }
            return false
        }
    }

    @Test func renderedOnlyBuildLeavesOutAnUnrenderedGraphicUntilItRenders() async throws {
        let pageURL = try writePage()
        defer { try? FileManager.default.removeItem(at: pageURL.deletingLastPathComponent()) }
        let mediaRef = "template-\(UUID().uuidString)"

        let early = try await build(pageURL, mediaRef: mediaRef, templateRenders: .renderedOnly)
        #expect(early.unrenderedMediaRefs == [mediaRef])
        #expect(early.offlineMediaRefs.isEmpty)
        #expect(!hasGraphicTrack(early))

        let complete = try await build(pageURL, mediaRef: mediaRef, templateRenders: .wait)
        let video = try #require(await TemplateVideoGenerator.renderedVideo(page: Self.page, fileURL: pageURL))
        defer { try? FileManager.default.removeItem(at: video) }
        #expect(complete.unrenderedMediaRefs.isEmpty)
        #expect(hasGraphicTrack(complete))
    }

    @Test func findingARenderMarksItUsedSoTheLaunchTrimKeepsIt() async throws {
        let pageURL = try writePage()
        defer { try? FileManager.default.removeItem(at: pageURL.deletingLastPathComponent()) }
        var video = try await TemplateVideoGenerator.video(page: Self.page, fileURL: pageURL)
        defer { try? FileManager.default.removeItem(at: video) }
        let longAgo = Date(timeIntervalSinceNow: -30 * 24 * 60 * 60)
        var values = URLResourceValues()
        values.contentAccessDate = longAgo
        values.contentModificationDate = longAgo
        try video.setResourceValues(values)

        _ = await TemplateVideoGenerator.renderedVideo(page: Self.page, fileURL: pageURL)

        let accessed = try #require(try URL(filePath: video.path).resourceValues(forKeys: [.contentAccessDateKey]).contentAccessDate)
        #expect(Date.now.timeIntervalSince(accessed) < 60)
    }
}
