import Foundation
import Testing
@testable import VideroCore

@Suite("Clip source timing")
struct ClipTimingTests {
    private func clip(start: Int = 100, duration: Int = 60, trimStart: Int = 30, speed: Double = 1) -> Clip {
        Clip(mediaRef: "m", startFrame: start, durationFrames: duration, trimStartFrame: trimStart, speed: speed)
    }

    @Test(arguments: [(100, 1.0), (130, 2.0), (159, 2.9666666666666667)])
    func mapsTimelineFrameThroughTrim(frame: Int, seconds: Double) throws {
        let value = try #require(clip().sourceSeconds(atTimelineFrame: frame, fps: 30))
        #expect(abs(value - seconds) < 1e-9)
    }

    @Test(arguments: [99, 160])
    func framesOutsideTheClipHaveNoSourceTime(frame: Int) {
        #expect(clip().sourceSeconds(atTimelineFrame: frame, fps: 30) == nil)
    }

    @Test func zeroFpsHasNoSourceTime() {
        #expect(clip().sourceSeconds(atTimelineFrame: 110, fps: 0) == nil)
    }

    @Test(arguments: [0.5, 1.0, 2.0])
    func invertsTimelineFrameForConstantSpeed(speed: Double) throws {
        let c = clip(speed: speed)
        for frame in c.startFrame..<c.endFrame {
            let seconds = try #require(c.sourceSeconds(atTimelineFrame: frame, fps: 30))
            #expect(c.timelineFrame(sourceSeconds: seconds, fps: 30) == frame)
        }
    }

    @Test func invertsTimelineFrameThroughASpeedRamp() throws {
        var c = clip(duration: 90)
        c.speedCurve = SpeedCurve(points: [.init(position: 0, factor: 0.5), .init(position: 1, factor: 2)])
        for frame in c.startFrame..<c.endFrame {
            let seconds = try #require(c.sourceSeconds(atTimelineFrame: frame, fps: 30))
            #expect(c.timelineFrame(sourceSeconds: seconds, fps: 30) == frame)
        }
    }
}

@Suite("Timeline visual clips")
struct TimelineVisualClipsTests {
    @Test func listsVisibleVideoClipsTopTrackFirst() {
        let top = Clip(id: "top", mediaRef: "a", startFrame: 0, durationFrames: 10)
        let bottom = Clip(id: "bottom", mediaRef: "b", startFrame: 5, durationFrames: 10)
        let hidden = Clip(id: "hidden", mediaRef: "c", startFrame: 0, durationFrames: 10)
        let audio = Clip(id: "audio", mediaRef: "d", mediaType: .audio, startFrame: 0, durationFrames: 10)
        let timeline = Timeline(tracks: [
            Track(type: .video, clips: [top]),
            Track(type: .video, hidden: true, clips: [hidden]),
            Track(type: .audio, clips: [audio]),
            Track(type: .video, clips: [bottom]),
        ])
        #expect(timeline.visualClips(at: 7).map(\.id) == ["top", "bottom"])
        #expect(timeline.visualClips(at: 12).map(\.id) == ["bottom"])
        #expect(timeline.visualClips(at: 15).isEmpty)
    }
}

@Suite("Media manifest paths")
struct MediaManifestPathTests {
    private func entry(_ source: MediaSource) -> MediaManifestEntry {
        MediaManifestEntry(id: "m", name: "m", type: .video, source: source, duration: 1)
    }

    @Test func projectMediaResolvesInsideThePackage() {
        let package = URL(fileURLWithPath: "/p/x.videro", isDirectory: true)
        let url = entry(.project(relativePath: "media/a.mov")).expectedURL(projectURL: package)
        #expect(url == package.appendingPathComponent("media/a.mov", isDirectory: false))
    }

    @Test func projectMediaWithoutAPackageHasNoURL() {
        #expect(entry(.project(relativePath: "media/a.mov")).expectedURL(projectURL: nil) == nil)
    }

    @Test func externalMediaKeepsItsAbsolutePath() {
        let url = entry(.external(absolutePath: "/footage/b.mov")).expectedURL(projectURL: nil)
        #expect(url == URL(fileURLWithPath: "/footage/b.mov", isDirectory: false))
    }
}
