import Foundation
import Testing
@testable import VideroCore

@Suite("Template pages")
struct TemplatePageTests {
    private let page = """
        <html><head><title>T</title></head><body>
        <div id="root"
          data-composition-id="lower-third" data-width="1080" data-height="1920"
          data-duration="8.6" data-fps="30">
          <div data-composition-id="inner" data-duration="2"></div>
        </div>
        <audio src="assets/sfx/typing.m4a" data-start="0.75" data-duration="1.25" data-volume="0.09"></audio>
        <audio data-start='3' src='assets/sfx/pop.m4a'></audio>
        </body></html>
        """

    @Test func canvasLengthAndSoundsComeFromTheRootComposition() {
        let parsed = TemplatePage(html: page)
        #expect(parsed.width == 1080 && parsed.height == 1920)
        #expect(parsed.durationSeconds == 8.6)
        #expect(parsed.sounds == [
            .init(source: "assets/sfx/typing.m4a", startSeconds: 0.75, durationSeconds: 1.25, volume: 0.09),
            .init(source: "assets/sfx/pop.m4a", startSeconds: 3, durationSeconds: nil, volume: 1),
        ])
    }

    @Test func pagesWithPlaceholderFootageAreOverlaysWithoutTheFootageSound() {
        let overlay = TemplatePage(html: """
            <div data-composition-id="main"><video src="assets/placeholder-video.mp4"></video>
            <audio src="assets/placeholder-video.mp4"></audio><audio src="assets/sfx/pop.mp3"></audio></div>
            """)
        #expect(overlay.isOverlay)
        #expect(overlay.sounds.map(\.source) == ["assets/sfx/pop.mp3"])
        #expect(!TemplatePage(html: page).isOverlay)
    }

    @Test(arguments: [
        (#"<div data-width="720" data-height="1280">"#, 720, 1280),
        (#"<div data-width="0">"#, 1920, 1080),
        ("<div>", 1920, 1080),
    ])
    func canvasFallsBackToFullHD(html: String, width: Int, height: Int) {
        let parsed = TemplatePage(html: html)
        #expect(parsed.width == width && parsed.height == height)
    }

    @Test func taggingNamesTheLibraryTemplateOnceInTheHead() {
        let tagged = TemplatePage.tagging(TemplatePage.tagging(page, templateId: "old"), templateId: "lower-third")
        #expect(TemplatePage(html: tagged).templateId == "lower-third")
        #expect(tagged.components(separatedBy: "videro-template").count == 2)
        #expect(tagged.contains("<head>\n<meta name=\"videro-template\""))
        #expect(TemplatePage(html: page).templateId == nil)
    }
}

@Suite("Template sound effects")
struct TemplateSoundPlacementTests {
    private let template = MediaInfo(id: "page", type: .template, durationSeconds: 8, hasAudio: false, sourceWidth: 1920, sourceHeight: 1080)
    private let typing = MediaInfo(id: "typing", type: .audio, durationSeconds: 4, hasAudio: true)

    private func sound(at seconds: Double, for duration: Double? = 1) -> TemplateSoundMedia {
        TemplateSoundMedia(media: typing, sound: .init(source: "typing.m4a", startSeconds: seconds, durationSeconds: duration, volume: 0.5))
    }

    @Test func soundsAreTimedFromTheTemplateStartAndLinkedToIt() throws {
        var timeline = Timeline(tracks: [Track(type: .video)])
        let clipId = try #require(timeline.placeClip(media: template, trackIndex: 0, startFrame: 60, durationFrames: 240).first)

        let ids = timeline.placeTemplateSounds([sound(at: 1), sound(at: 9)], forClipId: clipId)

        let placed = try #require(ids.first.flatMap(timeline.clip(id:)))
        #expect(ids.count == 1)
        #expect(placed.startFrame == 90 && placed.durationFrames == 30 && placed.volume == 0.5)
        #expect(placed.linkGroupId != nil && placed.linkGroupId == timeline.clip(id: clipId)?.linkGroupId)
    }

    @Test func placingAgainReplacesTheEarlierSounds() throws {
        var timeline = Timeline(tracks: [Track(type: .video)])
        let clipId = try #require(timeline.placeClip(media: template, trackIndex: 0, startFrame: 0, durationFrames: 240).first)
        timeline.placeTemplateSounds([sound(at: 1), sound(at: 2)], forClipId: clipId)

        let ids = timeline.placeTemplateSounds([sound(at: 3, for: nil)], forClipId: clipId)

        #expect(timeline.templateSoundClipIds(of: clipId) == ids)
        #expect(ids.first.flatMap(timeline.clip(id:))?.durationFrames == 120)
        #expect(timeline.placeTemplateSounds([], forClipId: clipId).isEmpty)
        #expect(timeline.clip(id: clipId)?.linkGroupId == nil)
    }
}
