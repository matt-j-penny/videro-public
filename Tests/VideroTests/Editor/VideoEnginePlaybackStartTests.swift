import AVFoundation
import Foundation
import Testing
@testable import Videro

@Suite("VideoEngine — playback start", .serialized)
@MainActor
struct VideoEnginePlaybackStartTests {
    @Test func playFromParkedFrameKeepsPlayerPosition() async throws {
        let (editor, engine, videoURL) = try await makeEngine()
        defer { tearDown(editor, engine, videoURL) }

        let parked = CMTime(value: 7, timescale: 10)
        #expect(await engine.player.seek(to: parked, toleranceBefore: .zero, toleranceAfter: .zero))
        editor.currentFrame = 3

        engine.play()
        await engine.playbackStartTask?.value

        #expect(engine.player.currentTime() >= parked)
        #expect(engine.player.rate > 0)
    }

    @Test func playSeeksWhenPlayheadMovedAwayFromPlayer() async throws {
        let (editor, engine, videoURL) = try await makeEngine()
        defer { tearDown(editor, engine, videoURL) }

        editor.currentFrame = 6

        engine.play()
        await engine.playbackStartTask?.value

        #expect(engine.player.currentTime() >= CMTime(value: 6, timescale: 5))
    }

    @Test func playStartsClockOnlyAfterPreroll() async throws {
        let (editor, engine, videoURL) = try await makeEngine()
        defer { tearDown(editor, engine, videoURL) }

        engine.play()

        #expect(engine.player.rate == 0)
        #expect(editor.isPlaying)
        await engine.playbackStartTask?.value
        #expect(engine.player.rate > 0)
    }

    @Test func pauseDuringPrerollKeepsPlayerStopped() async throws {
        let (editor, engine, videoURL) = try await makeEngine()
        defer { tearDown(editor, engine, videoURL) }

        engine.play()
        let start = try #require(engine.playbackStartTask)
        engine.pause()
        await start.value

        #expect(engine.player.rate == 0)
        #expect(engine.playbackStartTask == nil)
        #expect(editor.isPlaying == false)
    }

    @Test func pauseLeavesPlayheadOnPlayerFrame() async throws {
        let (editor, engine, videoURL) = try await makeEngine()
        defer { tearDown(editor, engine, videoURL) }

        engine.play()
        await engine.playbackStartTask?.value
        #expect(await engine.player.seek(to: CMTime(value: 15, timescale: 10), toleranceBefore: .zero, toleranceAfter: .zero))
        engine.pause()

        let playerFrame = SourceMediaTimebase.relativeFrame(
            absoluteTime: engine.player.currentTime(),
            fps: 5,
            trackStart: .zero
        )
        #expect(editor.currentFrame == playerFrame)
        #expect(editor.isPlaying == false)
    }

    private func makeEngine() async throws -> (EditorViewModel, VideoEngine, URL) {
        let videoURL = try await FixtureVideo.write(scenes: [
            .init(rgb: (240, 20, 20), seconds: 1),
            .init(rgb: (20, 20, 240), seconds: 1),
        ], fps: 5, size: 64)
        let editor = EditorViewModel()
        let source = MediaAsset(url: videoURL, type: .video, name: "Two colors", duration: 2)
        source.sourceWidth = 64
        source.sourceHeight = 64
        source.sourceFPS = 5
        source.hasAudio = false
        editor.importMediaAsset(source)
        var timeline = Timeline()
        timeline.fps = 5
        timeline.width = 64
        timeline.height = 64
        timeline.tracks = [Fixtures.videoTrack(clips: [
            Fixtures.clip(mediaRef: source.id, start: 0, duration: 10),
        ])]
        editor.timeline = timeline
        let engine = VideoEngine(editor: editor)
        editor.videoEngine = engine
        engine.rebuild()
        try await #require(engine.rebuildTask).value
        return (editor, engine, videoURL)
    }

    private func tearDown(_ editor: EditorViewModel, _ engine: VideoEngine, _ videoURL: URL) {
        engine.pause()
        engine.teardown()
        editor.videoEngine = nil
        Task.detached { try? FileManager.default.removeItem(at: videoURL) }
    }
}
