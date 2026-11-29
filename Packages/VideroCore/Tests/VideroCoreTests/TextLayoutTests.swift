import Foundation
import Testing
@testable import VideroCore

/// Half the render size per character, 1.2× per line; records what it was asked.
private final class FakeMeasurer {
    var requests: [TextMeasurement] = []

    func measure(_ m: TextMeasurement) -> TextSize {
        requests.append(m)
        let lines = m.text.split(separator: "\n", omittingEmptySubsequences: false)
        return TextSize(width: Double(lines.map(\.count).max() ?? 0) * m.renderSize * 0.5, height: Double(lines.count) * m.renderSize * 1.2)
    }
}

@Suite("Text box layout")
struct TextLayoutTests {
    @Test func plainBoxIsTheRoundedMeasurementPlusSlack() {
        let measurer = FakeMeasurer()
        let size = TextLayout.naturalSize(content: "Hey", style: TextStyle(fontSize: 100), maxWidth: 1000, canvasHeight: 1080, measure: measurer.measure)
        #expect(size == TextSize(width: 150 + 4, height: 120 + 4))
        #expect(measurer.requests.first?.maxWidth == 1000 && measurer.requests.first?.renderSize == 100)
    }

    @Test func shadowOutlineAndBackgroundAddRoomOnBothSides() {
        var style = TextStyle(fontSize: 100)
        style.shadow = .init(enabled: true, offsetX: 20, offsetY: -2, blur: 6)
        style.border = .init(enabled: true, width: 5)
        style.background = .init(enabled: true, paddingX: 10, paddingY: 7)
        let size = TextLayout.naturalSize(content: "Hey", style: style, maxWidth: nil, canvasHeight: 2160, measure: FakeMeasurer().measure)
        // At 2× canvas: shadow max(12, 6 + |offset|) × 2 × 2, outline ceil(200 × 5 / 100) × 2, background padding × 2 × 2.
        #expect(size.width == 300 + 104 + 20 + 40 + 4)
        #expect(size.height == 240 + 48 + 20 + 28 + 4)
    }

    @Test func fontScaleScalesTheStyleTheWrapWidthAndTheSlack() {
        let measurer = FakeMeasurer()
        var style = TextStyle(fontSize: 50, tracking: 2, lineSpacing: 10)
        style.fontScale = 2
        let size = TextLayout.naturalSize(content: "ab", style: style, maxWidth: 400, canvasHeight: 1080, measure: measurer.measure)
        let request = measurer.requests[0]
        #expect(request.renderSize == 100 && request.maxWidth == 800 && request.style.fontScale == 1)
        #expect(request.trackingPixels == 4 && request.lineSpacingPixels == 20)
        #expect(size == TextSize(width: 100 + 8, height: 120 + 8))
    }

    @Test func emptyContentMeasuresASpaceInTheStyleCase() {
        let measurer = FakeMeasurer()
        _ = TextLayout.naturalSize(content: "", style: TextStyle(), maxWidth: nil, canvasHeight: 1080, measure: measurer.measure)
        _ = TextLayout.naturalSize(content: "Hi", style: TextStyle(fontCase: .uppercase), maxWidth: nil, canvasHeight: 1080, measure: measurer.measure)
        #expect(measurer.requests.map(\.text) == [" ", "HI"] && measurer.requests[0].maxWidth == nil)
    }

    @Test(arguments: [(TextStyle.Alignment.left, 0.1), (.center, 0.1 + (0.4 - 0.1) / 2), (.right, 0.5 - 0.1)])
    func fittingKeepsTheAlignmentEdgeAndVerticalCenter(alignment: TextStyle.Alignment, expectedLeft: Double) {
        var clip = Clip(mediaRef: "", mediaType: .text, sourceClipType: .text, startFrame: 0, durationFrames: 30,
                        transform: Transform(topLeft: (0.1, 0.2), width: 0.4, height: 0.2))
        clip.textContent = "Hey"
        clip.textStyle = TextStyle(fontSize: 100, alignment: alignment)
        let changed = clip.fitTextToContent(canvasWidth: 1540, canvasHeight: 1080, measure: FakeMeasurer().measure)
        #expect(changed)
        #expect(abs(clip.transform.width - 0.1) < 1e-9 && abs(clip.transform.height - 124.0 / 1080) < 1e-9)
        #expect(abs(clip.transform.topLeft.x - expectedLeft) < 1e-9 && abs(clip.transform.centerY - 0.3) < 1e-9)
        let changedAgain = clip.fitTextToContent(canvasWidth: 1540, canvasHeight: 1080, measure: FakeMeasurer().measure)
        #expect(!changedAgain)
    }

    @Test func placementCentersAutoFitBoxesAndSkipsMissingTracks() throws {
        var timeline = Timeline(tracks: [Track(type: .video)])
        let specs = [
            TextClipSpec(trackIndex: 0, startFrame: 30, durationFrames: 30, content: "Hey", style: TextStyle(fontSize: 100), transform: nil),
            TextClipSpec(trackIndex: 4, startFrame: 0, durationFrames: 30, content: "Lost", style: TextStyle(), transform: nil),
        ]
        let ids = timeline.placeTextClips(specs, clearingRegions: true, measure: FakeMeasurer().measure)
        let clip = try #require(timeline.tracks[0].clips.first)
        #expect(ids == [clip.id] && clip.textContent == "Hey")
        #expect(abs(clip.transform.centerX - 0.5) < 1e-9 && abs(clip.transform.centerY - 0.5) < 1e-9)
        #expect(abs(clip.transform.width - 154.0 / Double(timeline.width)) < 1e-9)
    }

    @Test func aCaptionTrackThatPlacesNothingLeavesTheTimelineUnchanged() {
        var timeline = Timeline(tracks: [Track(type: .audio)])
        let before = timeline
        let ids = timeline.placeCaptionTrack([], measure: FakeMeasurer().measure)
        #expect(ids.isEmpty)
        #expect(timeline == before)
    }
}
