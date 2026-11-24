import AVFoundation
import Foundation
import Testing
@testable import Videro

@Suite("Screen recording")
@MainActor
struct ScreenRecordingTests {
    @Test(arguments: [
        (CGSize(width: 1512, height: 982), 2.0, 3024, 1964),
        (CGSize(width: 801, height: 601), 1.0, 800, 600),
        (CGSize(width: 640.5, height: 360.5), 2.0, 1280, 720),
    ])
    func videoSizeUsesEvenPixelDimensions(pointSize: CGSize, scale: Double, width: Int, height: Int) throws {
        let size = try #require(ScreenRecordingVideoSize(pointSize: pointSize, pixelScale: scale))
        #expect(size.width == width)
        #expect(size.height == height)
    }

    @Test(arguments: [
        (CGSize.zero, 2.0),
        (CGSize(width: 1, height: 800), 1.0),
        (CGSize(width: 800, height: 600), 0.0),
        (CGSize(width: CGFloat.infinity, height: 600), 1.0),
        (CGSize(width: CGFloat.nan, height: 600), 1.0),
        (CGSize(width: 20_000, height: 600), 1.0),
    ])
    func videoSizeRejectsUnusableContent(pointSize: CGSize, scale: Double) {
        #expect(ScreenRecordingVideoSize(pointSize: pointSize, pixelScale: scale) == nil)
    }

    @Test func recordingInstallsEveryFileIntoItsOwnFolderAsOneUndoStep() async throws {
        let fixture = try makeEditor()
        defer { fixture.cleanup() }
        let editor = fixture.editor

        let assets = try await editor.addRecordingToMedia([
            RecordedMedia(url: try await stagedRecording(), kind: .screen),
            RecordedMedia(url: try await stagedRecording(), kind: .camera),
        ], name: "Take 1").map(\.asset)
        let later = try await editor.addRecordingToMedia(
            [RecordedMedia(url: try await stagedRecording(), kind: .screen)],
            name: "Take 2"
        ).map(\.asset)

        let recordings = try #require(editor.folders.first { $0.parentFolderId == nil })
        let takes = editor.subfolders(of: recordings.id)
        #expect(editor.folders.count == 3)
        #expect(takes.map(\.name) == ["Take 1", "Take 2"])
        #expect(assets.allSatisfy { $0.folderId == takes[0].id })
        #expect(later.allSatisfy { $0.folderId == takes[1].id })
        #expect(assets.map(\.name) == ["Take 1", "Take 1 – Camera"])
        #expect(assets.allSatisfy { $0.type == .video && $0.duration > 0 })
        let projectPath = try #require(editor.projectURL).path
        let installedURLs = assets.map(\.url)
        #expect(installedURLs.allSatisfy { $0.path.hasPrefix(projectPath) })
        #expect(Set(installedURLs).count == 2)
        #expect(await Task.detached {
            installedURLs.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }
        }.value)

        fixture.undoManager.undo()
        #expect(editor.mediaAssets.map(\.id) == assets.map(\.id))
        fixture.undoManager.undo()
        #expect(editor.mediaAssets.isEmpty)
        #expect(editor.folders.isEmpty)
    }

    @Test func recordingInstallKeepsFilesThatSucceededWhenALaterOneFails() async throws {
        let fixture = try makeEditor()
        defer { fixture.cleanup() }
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID().uuidString).mov")

        await #expect(throws: (any Error).self) {
            try await fixture.editor.addRecordingToMedia([
                RecordedMedia(url: try await stagedRecording(), kind: .screen),
                RecordedMedia(url: missing, kind: .camera),
            ], name: "Take")
        }
        #expect(fixture.editor.mediaAssets.map(\.name) == ["Take"])
    }

    @Test func recordingInstallRequiresAProject() async throws {
        let editor = EditorViewModel()
        let stagedURL = try await stagedRecording()
        defer { Task.detached { try? FileManager.default.removeItem(at: stagedURL) } }

        await #expect(throws: EditorViewModel.RecordingInstallError.self) {
            try await editor.addRecordingToMedia([RecordedMedia(url: stagedURL, kind: .screen)], name: "Take")
        }
        #expect(editor.mediaAssets.isEmpty)
        #expect(await Task.detached { FileManager.default.fileExists(atPath: stagedURL.path) }.value)
    }

    @Test func cameraQualityFallsBackToTheNextLowerResolution() {
        let hd = CameraResolution(width: 1920, height: 1080)
        let small = CameraResolution(width: 1280, height: 720)
        let odd = CameraResolution(width: 640, height: 480)

        #expect(CameraQuality.p2160.preferredResolutions.map(\.height) == [2160, 1440, 1080, 720])
        #expect(CameraQuality.p720.preferredResolutions == [small])
        #expect(CameraQuality.supported(by: [odd, hd, small]) == [.p720, .p1080])
        #expect(CameraQuality.p2160.effective(for: [odd, small, hd]) == .p1080)
        #expect(CameraQuality.p1080.effective(for: [small]) == .p720)
        #expect(CameraQuality.p720.effective(for: [hd]) == nil)
        #expect(CameraQuality.p1080.effective(for: [odd]) == nil)
    }

    @Test(arguments: [
        (Float(0), Float(0)),
        (Float(-1), Float(0)),
        (Float.nan, Float(0)),
        (Float(0.001), Float(0)),
        (Float(1), Float(1)),
        (Float(4), Float(1)),
    ])
    func microphoneLevelIsClampedToTheMeterRange(peak: Float, expected: Float) {
        #expect(MicrophoneLevel.normalized(peak: peak) == expected)
    }

    @Test func microphoneLevelRisesWithLoudness() {
        let quiet = MicrophoneLevel.normalized(peak: 0.01)
        let loud = MicrophoneLevel.normalized(peak: 0.5)
        #expect(quiet > 0 && quiet < loud && loud < 1)
    }

    @Test func planLeavesOutWhatTheModeCannotRecord() {
        var plan = RecordingPlan(
            mode: .screenAndCamera,
            cameraID: "camera",
            cameraQuality: .standard,
            microphoneID: "mic",
            capturesSystemAudio: true
        )
        #expect(plan.recordsScreen && plan.activeCameraID == "camera" && plan.recordsSystemAudio)

        plan.mode = .screenOnly
        #expect(plan.recordsScreen && plan.activeCameraID == nil && plan.recordsSystemAudio)

        plan.mode = .cameraOnly
        #expect(!plan.recordsScreen && plan.activeCameraID == "camera" && !plan.recordsSystemAudio)
    }

    @Test func settingsPersistAcrossControllers() throws {
        let suite = "recording-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let editor = EditorViewModel()

        let first = ScreenRecordingController(editor: editor, defaults: defaults)
        #expect(first.cameraID == nil)
        #expect(first.microphoneID == nil)
        #expect(!first.capturesSystemAudio)
        #expect(first.mode == .screenAndCamera)
        #expect(first.cameraQuality == .p1080)
        first.cameraID = "camera-1"
        first.microphoneID = "mic-1"
        first.capturesSystemAudio = true
        first.microphoneID = nil
        first.mode = .cameraOnly
        first.cameraQuality = .p2160

        let second = ScreenRecordingController(editor: editor, defaults: defaults)
        #expect(second.cameraID == "camera-1")
        #expect(second.microphoneID == nil)
        #expect(second.capturesSystemAudio)
        #expect(second.mode == .cameraOnly)
        #expect(second.cameraQuality == .p2160)
    }

    @Test func recordingStacksOnNewTracksLinkedAsOneUndoStep() async throws {
        let fixture = try makeEditor()
        defer { fixture.cleanup() }
        let editor = fixture.editor
        var timeline = Timeline()
        timeline.fps = 5
        timeline.width = 64
        timeline.height = 64
        timeline.tracks = [Fixtures.videoTrack(clips: [Fixtures.clip(mediaRef: "existing", start: 0, duration: 30)])]
        editor.timeline = timeline
        let before = editor.timeline
        let recording = try await editor.addRecordingToMedia([
            RecordedMedia(url: try await stagedRecording(), kind: .screen),
            RecordedMedia(url: try await stagedRecording(), kind: .camera),
            RecordedMedia(url: try await stagedAudio(), kind: .microphone),
        ], name: "Take")
        editor.currentFrame = 10

        let clipIds = editor.addRecordingToTimeline(recording)

        let tracks = editor.timeline.tracks
        #expect(tracks.map(\.type) == [.video, .video, .video, .audio])
        let camera = try #require(tracks[0].clips.first)
        let screen = try #require(tracks[1].clips.first)
        let microphone = try #require(tracks[3].clips.first)
        #expect(camera.mediaRef == recording[1].asset.id)
        #expect(screen.mediaRef == recording[0].asset.id)
        #expect(microphone.mediaRef == recording[2].asset.id)
        #expect(tracks[2].clips.map(\.mediaRef) == ["existing"])
        #expect([camera, screen, microphone].allSatisfy { $0.startFrame == 10 })
        let group = try #require(screen.linkGroupId)
        #expect(camera.linkGroupId == group)
        #expect(microphone.linkGroupId == group)
        #expect(camera.transform.width < screen.transform.width)
        #expect(Set(clipIds) == Set([camera.id, screen.id, microphone.id]))
        #expect(editor.selectedClipIds == Set(clipIds))

        fixture.undoManager.undo()
        #expect(editor.timeline.tracks == before.tracks)
    }

    @Test func addingARemovedRecordingToTheTimelineChangesNothing() async throws {
        let fixture = try makeEditor()
        defer { fixture.cleanup() }
        let recording = try await fixture.editor.addRecordingToMedia(
            [RecordedMedia(url: try await stagedRecording(), kind: .screen)],
            name: "Take"
        )
        fixture.undoManager.undo()
        let before = fixture.editor.timeline

        #expect(fixture.editor.addRecordingToTimeline(recording).isEmpty)
        #expect(fixture.editor.timeline == before)
        #expect(!fixture.undoManager.canUndo)
    }

    @Test func pausesAreCutOutOfLaterTimes() {
        var timeline = RecordingPauseTimeline()
        let origin = seconds(10)
        #expect(timeline.adjusted(seconds(12), origin: origin) == seconds(12))

        timeline.pause(at: seconds(13))
        #expect(timeline.isPaused)
        #expect(timeline.adjusted(seconds(12.5), origin: origin) == seconds(12.5))
        #expect(timeline.adjusted(seconds(14), origin: origin) == nil)
        #expect(timeline.adjustedClamped(seconds(14), origin: origin) == seconds(13))

        timeline.resume(at: seconds(15))
        timeline.pause(at: seconds(20))
        timeline.resume(at: seconds(21))
        #expect(!timeline.isPaused)
        #expect(timeline.adjusted(seconds(14), origin: origin) == nil)
        #expect(timeline.adjusted(seconds(15), origin: origin) == seconds(13))
        #expect(timeline.adjusted(seconds(18), origin: origin) == seconds(16))
        #expect(timeline.adjusted(seconds(22), origin: origin) == seconds(19))
        #expect(timeline.adjustedClamped(seconds(20.5), origin: origin) == seconds(18))
    }

    @Test func pauseBeforeTheFirstFrameOnlyCountsFromTheOrigin() {
        var timeline = RecordingPauseTimeline()
        timeline.pause(at: seconds(8))
        timeline.resume(at: seconds(9))
        timeline.pause(at: seconds(9.5))
        timeline.resume(at: seconds(11))
        let origin = seconds(10)

        #expect(timeline.adjusted(seconds(10.5), origin: origin) == nil)
        #expect(timeline.adjusted(seconds(12), origin: origin) == seconds(11))
    }

    @Test func repeatedPauseAndStrayResumeAreIgnored() {
        var timeline = RecordingPauseTimeline()
        timeline.resume(at: seconds(1))
        timeline.pause(at: seconds(2))
        timeline.pause(at: seconds(3))
        timeline.resume(at: seconds(4))
        timeline.resume(at: seconds(9))

        #expect(timeline.adjusted(seconds(10), origin: .zero) == seconds(8))
    }

    private func seconds(_ value: Double) -> CMTime {
        CMTime(seconds: value, preferredTimescale: 600)
    }

    private struct EditorFixture {
        let editor: EditorViewModel
        let undoManager: UndoManager
        let root: URL

        func cleanup() {
            let root = root
            Task.detached { try? FileManager.default.removeItem(at: root) }
        }
    }

    private func makeEditor() throws -> EditorFixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("screen-recording-\(UUID().uuidString)", isDirectory: true)
        let editor = EditorViewModel()
        editor.projectURL = root.appendingPathComponent("Recording.videro", isDirectory: true)
        let undoManager = UndoManager()
        editor.undo.attach(undoManager)
        return EditorFixture(editor: editor, undoManager: undoManager, root: root)
    }

    private func stagedAudio() async throws -> URL {
        try await Task.detached {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("recording-audio-\(UUID().uuidString).caf")
            let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100))
            buffer.frameLength = 44_100
            try file.write(from: buffer)
            return url
        }.value
    }

    private func stagedRecording() async throws -> URL {
        try await FixtureVideo.write(scenes: [.init(rgb: (20, 200, 20), seconds: 1)], fps: 5, size: 64)
    }
}
