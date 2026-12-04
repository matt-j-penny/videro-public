import AppKit
import AVFoundation
import Observation
import ScreenCaptureKit

enum RecordingMode: String, CaseIterable, Identifiable, Sendable {
    case screenAndCamera
    case screenOnly
    case cameraOnly

    var id: String { rawValue }
    var includesScreen: Bool { self != .cameraOnly }
    var includesCamera: Bool { self != .screenOnly }
}

/// The settings one take is recorded with, fixed when Record is pressed.
struct RecordingPlan: Equatable, Sendable {
    var mode: RecordingMode
    var cameraID: String?
    var cameraQuality: CameraQuality
    var microphoneID: String?
    var capturesSystemAudio: Bool

    var recordsScreen: Bool { mode.includesScreen }
    /// The camera to record, or `nil` when the mode leaves it out.
    var activeCameraID: String? { mode.includesCamera ? cameraID : nil }
    /// System audio comes from the screen capture, so a camera-only take can't include it.
    var recordsSystemAudio: Bool { recordsScreen && capturesSystemAudio }
}

/// Why the chosen microphone can't be recorded. A take goes ahead without it rather than not starting.
enum RecordingMicrophoneProblem: String, Equatable, Sendable {
    case notConnected
    case accessDenied

    /// The shared rule for the setup panel and the start of a take: a chosen microphone missing from `available`.
    static func connection(of microphoneID: String?, among available: [RecordingDevice]) -> RecordingMicrophoneProblem? {
        guard let microphoneID, !available.contains(where: { $0.id == microphoneID }) else { return nil }
        return .notConnected
    }
}

/// Owns one editor's recording from setup and source selection to the finished media assets.
@MainActor @Observable
final class ScreenRecordingController: NSObject {
    enum State: Equatable {
        case idle
        case preparing
        case starting
        case recording(since: Date)
        case paused(elapsed: TimeInterval)
        case finishing
    }

    private enum DefaultsKey {
        static let mode = "recording.mode"
        static let cameraID = "recording.cameraID"
        static let cameraQuality = "recording.cameraQuality"
        static let microphoneID = "recording.microphoneID"
        static let capturesSystemAudio = "recording.capturesSystemAudio"
    }

    private enum RecordingFileError: LocalizedError {
        case unfinished

        var errorDescription: String? {
            "A recorded file couldn't be finished."
        }
    }

    private enum StopReason {
        case requested
        case sourceUnavailable
        case cameraUnavailable
        case writerFailed
        case lowDiskSpace
    }

    static let freeSpaceCheckInterval = Duration.seconds(1)
    /// Two AAC tracks at 192 kbps.
    private static let audioBytesPerSecond: Int64 = 48_000

    /// Recording stops itself below this much free space: room for another minute at the take's data rate, plus room
    /// to finish the files and move them into the project.
    static func minimumFreeSpace(screen: ScreenRecordingVideoSize?, camera: CameraResolution?) -> Int64 {
        let videoBitsPerSecond = (screen.map(ScreenRecorder.bitsPerSecond(for:)) ?? 0)
            + (camera.map(CameraRecorder.bitsPerSecond(for:)) ?? 0)
        return 500_000_000 + (Int64(videoBitsPerSecond / 8) + audioBytesPerSecond) * 60
    }

    private struct Take {
        let name: String
        let plan: RecordingPlan
        let files: ScreenRecordingFiles
        let screen: ScreenRecorder?
        let camera: CameraRecorder?
        let minimumFreeSpace: Int64
    }

    private(set) var state: State = .idle
    var isSetupPresented = false {
        didSet {
            guard isSetupPresented != oldValue else { return }
            if isSetupPresented {
                monitorDevices()
            } else {
                Task { await stopMonitoringDevices() }
            }
        }
    }
    private(set) var cameras: [RecordingDevice] = []
    private(set) var microphones: [RecordingDevice] = []
    private(set) var hasLoadedDevices = false
    private(set) var cameraResolutions: [CameraResolution] = []
    private(set) var freeSpaceBytes: Int64?
    /// The display or window chosen for the next take. It is kept between takes until it stops being recordable.
    private(set) var screenSource: ScreenRecordingSource?

    var mode: RecordingMode {
        didSet {
            defaults.set(mode.rawValue, forKey: DefaultsKey.mode)
            monitorDevices()
        }
    }
    var cameraID: String? {
        didSet {
            defaults.set(cameraID, forKey: DefaultsKey.cameraID)
            if cameraID != oldValue { refreshCameraResolutions() }
            monitorDevices()
        }
    }
    var cameraQuality: CameraQuality {
        didSet { defaults.set(cameraQuality.rawValue, forKey: DefaultsKey.cameraQuality) }
    }
    /// `nil` leaves the microphone out of the recording.
    var microphoneID: String? {
        didSet {
            defaults.set(microphoneID, forKey: DefaultsKey.microphoneID)
            monitorDevices()
        }
    }
    var capturesSystemAudio: Bool {
        didSet { defaults.set(capturesSystemAudio, forKey: DefaultsKey.capturesSystemAudio) }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private weak var editor: EditorViewModel?
    @ObservationIgnored private var isChoosingScreen = false
    @ObservationIgnored private var take: Take?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var freeSpaceTask: Task<Void, Never>?
    @ObservationIgnored private var statusItem: NSStatusItem?
    @ObservationIgnored private let overlayPanels = RecordingOverlayPanels()
    @ObservationIgnored private let clickMonitor = RecordingClickMonitor()
    /// The setup panel's live checks. Only this controller starts them, so a take can stop them before taking the devices.
    let cameraPreview = CameraPreviewMonitor()
    let microphoneLevels = MicrophoneLevelMonitor()

    /// The system picker and the menu bar item are app-wide, so only one editor records at a time.
    private static weak var active: ScreenRecordingController?

    init(editor: EditorViewModel, defaults: UserDefaults = .standard) {
        self.editor = editor
        self.defaults = defaults
        mode = defaults.string(forKey: DefaultsKey.mode).flatMap(RecordingMode.init(rawValue:)) ?? .screenAndCamera
        cameraID = defaults.string(forKey: DefaultsKey.cameraID)
        cameraQuality = defaults.string(forKey: DefaultsKey.cameraQuality).flatMap(CameraQuality.init(rawValue:)) ?? .standard
        microphoneID = defaults.string(forKey: DefaultsKey.microphoneID)
        capturesSystemAudio = defaults.bool(forKey: DefaultsKey.capturesSystemAudio)
    }

    var plan: RecordingPlan {
        RecordingPlan(
            mode: mode,
            cameraID: cameraID,
            cameraQuality: cameraQuality,
            microphoneID: microphoneID,
            capturesSystemAudio: capturesSystemAudio
        )
    }

    /// The resolutions the selected camera can record, lowest first. Empty until the camera has been queried.
    var supportedCameraQualities: [CameraQuality] {
        CameraQuality.supported(by: cameraResolutions)
    }

    /// What the selected camera will record at: the chosen quality, or the next lower one it supports.
    var effectiveCameraQuality: CameraQuality? {
        cameraQuality.effective(for: cameraResolutions)
    }

    /// Shown in the setup panel before a take that would go ahead without the chosen microphone.
    var microphoneProblem: RecordingMicrophoneProblem? {
        guard hasLoadedDevices else { return nil }
        return RecordingMicrophoneProblem.connection(of: microphoneID, among: microphones)
    }

    /// A take is in progress, whether running or paused.
    var isRecording: Bool {
        switch state {
        case .recording, .paused: true
        case .idle, .preparing, .starting, .finishing: false
        }
    }

    var isPaused: Bool {
        if case .paused = state { true } else { false }
    }

    func toggle() {
        switch state {
        case .idle: isSetupPresented.toggle()
        case .recording, .paused: stop()
        case .preparing, .starting, .finishing: break
        }
    }

    /// Loads what the setup panel shows: connected devices, the camera's sizes and free disk space.
    func refreshSetup() {
        let volumes = recordingVolumes
        Task {
            async let cameras = RecordingDevice.cameras()
            async let microphones = RecordingDevice.microphones()
            async let freeSpace = RecordingDevice.freeSpace(onVolumesOf: volumes)
            self.cameras = await cameras
            self.microphones = await microphones
            hasLoadedDevices = true
            freeSpaceBytes = await freeSpace
            if cameraID == nil || !self.cameras.contains(where: { $0.id == cameraID }) {
                cameraID = self.cameras.first?.id ?? cameraID
            }
            refreshCameraResolutions()
        }
    }

    /// Points the setup panel's camera preview and microphone meter at the chosen devices while the panel is open.
    private func monitorDevices() {
        guard isSetupPresented, state == .idle else { return }
        cameraPreview.show(deviceID: mode.includesCamera ? cameraID : nil)
        microphoneLevels.monitor(deviceID: microphoneID)
    }

    /// A camera opened by two sessions starves the recording one, so a take waits for this before it starts.
    private func stopMonitoringDevices() async {
        await cameraPreview.stop()
        await microphoneLevels.stop()
    }

    private func refreshCameraResolutions() {
        guard let cameraID else {
            cameraResolutions = []
            return
        }
        Task {
            let resolutions = await RecordingDevice.cameraResolutions(deviceID: cameraID)
            guard self.cameraID == cameraID else { return }
            cameraResolutions = resolutions
        }
    }

    /// Finishes and saves any recording in progress so closing the project keeps the take.
    func finishBeforeClosing() async {
        isSetupPresented = false
        if state == .preparing {
            task?.cancel()
            reset()
            return
        }
        if state == .starting { await task?.value }
        if isRecording { stop(offersTimeline: false) }
        if state == .finishing { await task?.value }
    }

    // MARK: - Start

    func startRecording() {
        guard state == .idle, let editor else { return }
        isSetupPresented = false
        let plan = plan
        guard editor.projectURL != nil else {
            editor.refuseWithToast(L10n.string("Save the project before recording."))
            return
        }
        guard plan.recordsScreen || plan.activeCameraID != nil else {
            editor.refuseWithToast(L10n.string("Choose a camera to record."))
            return
        }
        let source = plan.recordsScreen ? screenSource : nil
        guard !plan.recordsScreen || source != nil else {
            editor.refuseWithToast(L10n.string("Choose a screen to record."))
            return
        }
        if let active = Self.active, active !== self, active.state != .idle {
            editor.refuseWithToast(L10n.string("Another project is already recording."))
            return
        }
        Self.active = self
        state = .preparing
        let volumes = recordingVolumes
        let minimumFreeSpace = Self.minimumFreeSpace(
            screen: source?.size,
            camera: plan.activeCameraID == nil ? nil : plan.cameraQuality.resolution
        )
        task = Task { [weak self] in
            await self?.stopMonitoringDevices()
            if let freeSpace = await RecordingDevice.freeSpace(onVolumesOf: volumes),
               freeSpace < minimumFreeSpace {
                guard let self, state == .preparing else { return }
                freeSpaceBytes = freeSpace
                self.editor?.refuseWithToast(L10n.string("There isn't enough free disk space to record."))
                reset()
                return
            }
            let refusal = await Self.cameraRefusal(cameraID: plan.activeCameraID)
            let microphoneProblem = await Self.microphoneProblem(microphoneID: plan.microphoneID)
            guard let self, !Task.isCancelled, state == .preparing else { return }
            if let refusal {
                self.editor?.refuseWithToast(refusal)
                reset()
                return
            }
            var plan = plan
            if let microphoneProblem {
                Log.recording.warning("recording without microphone: \(microphoneProblem.rawValue)")
                plan.microphoneID = nil
                self.editor?.mediaPanelToast = MediaPanelToast(message: Self.message(for: microphoneProblem))
            }
            begin(plan, source: source, minimumFreeSpace: minimumFreeSpace)
        }
    }

    /// Opens the system picker. The choice comes back through the picker observer and reopens the setup panel.
    func chooseScreen() {
        guard state == .idle else { return }
        isChoosingScreen = true
        let picker = SCContentSharingPicker.shared
        var configuration = SCContentSharingPickerConfiguration()
        configuration.allowedPickerModes = [.singleDisplay, .singleWindow]
        picker.defaultConfiguration = configuration
        picker.add(self)
        picker.isActive = true
        picker.present()
    }

    private func finishChoosingScreen(_ source: ScreenRecordingSource?) {
        guard isChoosingScreen else { return }
        isChoosingScreen = false
        if let source { screenSource = source }
        if state == .idle { isSetupPresented = true }
    }

    private static func cameraRefusal(cameraID: String?) async -> String? {
        guard let cameraID else { return nil }
        guard await RecordingDevice.cameras().contains(where: { $0.id == cameraID }) else {
            return L10n.string("The selected camera is not connected.")
        }
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            return L10n.string("Allow Videro to use the camera in System Settings > Privacy & Security.")
        }
        return nil
    }

    private static func microphoneProblem(microphoneID: String?) async -> RecordingMicrophoneProblem? {
        guard microphoneID != nil else { return nil }
        if let problem = RecordingMicrophoneProblem.connection(of: microphoneID, among: await RecordingDevice.microphones()) {
            return problem
        }
        return await AVCaptureDevice.requestAccess(for: .audio) ? nil : .accessDenied
    }

    static func message(for problem: RecordingMicrophoneProblem) -> String {
        switch problem {
        case .notConnected:
            L10n.string("Recording without a microphone because the selected one isn't connected.")
        case .accessDenied:
            L10n.string("Recording without a microphone. Allow Videro to use it in System Settings > Privacy & Security.")
        }
    }

    /// `source` is the chosen display or window, or `nil` for a camera-only take.
    private func begin(_ plan: RecordingPlan, source: ScreenRecordingSource?, minimumFreeSpace: Int64) {
        guard state == .preparing, plan.recordsScreen == (source != nil), let projectURL = editor?.projectURL else { return }
        let files = ScreenRecordingFiles(directory: RecordingTakeStore.newTakeDirectory())
        let name = L10n.string("Recording \(Date.now.formatted(date: .abbreviated, time: .standard))")
        let info = RecordingTakeStore.Info(
            name: name,
            projectPath: projectURL.standardizedFileURL.path,
            processID: ProcessInfo.processInfo.processIdentifier
        )
        let camera = plan.activeCameraID.map { cameraID in
            CameraRecorder(
                deviceID: cameraID,
                preferredResolutions: plan.cameraQuality.preferredResolutions,
                outputURL: files.camera,
                isStandalone: source == nil,
                standaloneMicrophone: plan.microphoneID.map {
                    CameraRecorder.Microphone(deviceID: $0, outputURL: files.microphone)
                },
                onInterruption: { [weak self] in
                    Task { @MainActor in self?.cameraInterrupted() }
                }
            )
        }
        var screen: ScreenRecorder?
        var size: ScreenRecordingVideoSize?
        if let source {
            size = source.size
            guard let size else {
                fail(ScreenRecorderError.invalidContentSize)
                return
            }
            screen = ScreenRecorder(
                files: files,
                size: size,
                audio: ScreenRecordingAudioOptions(
                    capturesSystemAudio: plan.recordsSystemAudio,
                    microphoneID: plan.microphoneID
                ),
                onFirstFrame: { time in
                    Task { await camera?.begin(atHostTime: time) }
                },
                onInterruption: { [weak self] interruption in
                    Task { @MainActor in
                        switch interruption {
                        case .sourceUnavailable:
                            self?.screenSource = nil
                            self?.stop(reason: .sourceUnavailable)
                        case .writerFailed:
                            self?.stop(reason: .writerFailed)
                        }
                    }
                }
            )
        }
        let take = Take(
            name: name,
            plan: plan,
            files: files,
            screen: screen,
            camera: camera,
            minimumFreeSpace: minimumFreeSpace
        )
        self.take = take
        state = .starting
        task = Task { [weak self] in
            do {
                try await RecordingTakeStore.create(at: files.directory, info: info)
                try await camera?.prepare()
                if let source { try await screen?.start(source: source) }
            } catch {
                await camera?.discard()
                await screen?.discard()
                // A source that can't be captured, such as a closed window, has to be chosen again.
                if source != nil { self?.screenSource = nil }
                self?.fail(error)
                return
            }
            guard let self, state == .starting, self.take?.files.directory == files.directory else {
                await camera?.discard()
                await screen?.discard()
                return
            }
            state = .recording(since: .now)
            if let screen {
                clickMonitor.start { time, location, button, count in
                    Task { await screen.noteClick(atHostTime: time, location: location, button: button, count: count) }
                }
            }
            showStatusItem()
            watchFreeSpace()
            overlayPanels.show(recording: self, camera: camera?.preview)
            Log.recording.notice(
                "recording started mode=\(plan.mode.rawValue) screen=\(size.map { "\($0.width)x\($0.height)" } ?? "none") camera=\(camera != nil) microphone=\(plan.microphoneID != nil) systemAudio=\(plan.recordsSystemAudio)"
            )
        }
    }

    /// A full disk makes the writers fail and lose the take, so the take is stopped and saved while there is still room.
    private func watchFreeSpace() {
        guard let minimumFreeSpace = take?.minimumFreeSpace else { return }
        let volumes = recordingVolumes
        freeSpaceTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.freeSpaceCheckInterval)
                guard !Task.isCancelled else { return }
                let freeSpace = await RecordingDevice.freeSpace(onVolumesOf: volumes)
                guard let self, !Task.isCancelled, isRecording else { return }
                freeSpaceBytes = freeSpace
                if let freeSpace, freeSpace < minimumFreeSpace {
                    Log.recording.warning("recording stopping: free space \(freeSpace) bytes")
                    stop(reason: .lowDiskSpace)
                    return
                }
            }
        }
    }

    /// Takes are written under Application Support and then moved into the project.
    private var recordingVolumes: [URL] {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            + [editor?.projectURL].compactMap { $0?.deletingLastPathComponent() }
    }

    /// With a screen still recording the take carries on without the camera; a camera-only take ends here.
    private func cameraInterrupted() {
        guard isRecording, let take else { return }
        if take.screen == nil {
            stop(reason: .cameraUnavailable)
        } else {
            overlayPanels.closeCamera()
            editor?.mediaPanelToast = MediaPanelToast(
                message: L10n.string("The camera stopped. The screen is still recording."),
                kind: .warning
            )
        }
    }

    // MARK: - Unfinished takes

    /// Offers to bring back takes that a crash or forced quit left behind for this project.
    func recoverUnfinishedTakes() {
        guard let editor, let projectURL = editor.projectURL else { return }
        let active = Set([take?.files.directory].compactMap { $0 })
        Task { [weak self] in
            let takes = await RecordingTakeStore.unfinishedTakes(forProjectAt: projectURL, excluding: active)
            for unfinished in takes {
                guard let self, let editor = self.editor, editor.projectURL == projectURL else { return }
                let alert = NSAlert()
                alert.messageText = L10n.string("Recover an unfinished recording?")
                alert.informativeText = L10n.string(
                    "“\(unfinished.info.name)” was still recording when Videro last closed. What was captured can be added to this project."
                )
                alert.addButton(withTitle: L10n.string("Recover"))
                alert.addButton(withTitle: L10n.string("Not Now"))
                alert.addButton(withTitle: L10n.string("Discard")).hasDestructiveAction = true
                switch alert.runModal() {
                case .alertFirstButtonReturn:
                    do {
                        let saved = try await editor.addRecordingToMedia(unfinished.media, name: unfinished.info.name)
                        await RecordingTakeStore.remove(unfinished.directory)
                        reportSaved(saved.map(\.asset), editor: editor, reason: .requested, missing: [])
                    } catch {
                        await rescue(directory: unfinished.directory, name: unfinished.info.name, after: error)
                    }
                case .alertThirdButtonReturn:
                    await RecordingTakeStore.remove(unfinished.directory)
                default:
                    break
                }
            }
        }
    }

    /// Moves a take that couldn't be added to the project into the Movies folder so it isn't lost.
    private func rescue(
        directory: URL,
        name: String,
        title: String = L10n.string("The recording couldn't be added to the project."),
        after error: any Error
    ) async {
        Log.recording.error("recording kept outside the project: \(Log.detail(error))")
        let location: URL
        do {
            location = try await RecordingTakeStore.rescue(directory, named: name)
        } catch {
            Log.recording.error("recording rescue failed: \(Log.detail(error))")
            location = directory
        }
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = L10n.string("\(error.localizedDescription) Its files were kept in “\(location.path)”.")
        alert.addButton(withTitle: L10n.string("Reveal in Finder"))
        alert.addButton(withTitle: L10n.string("OK"))
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.activateFileViewerSelecting([location])
        }
    }

    // MARK: - Pause and cancel

    /// Every recorder gets the same clock reading, so the pause is cut identically from each file.
    func togglePause() {
        guard let take else { return }
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        switch state {
        case .recording(let since):
            state = .paused(elapsed: Date.now.timeIntervalSince(since))
            Task {
                await take.screen?.pause(atHostTime: now)
                await take.camera?.pause(atHostTime: now)
            }
        case .paused(let elapsed):
            state = .recording(since: Date.now.addingTimeInterval(-elapsed))
            Task {
                await take.screen?.resume(atHostTime: now)
                await take.camera?.resume(atHostTime: now)
            }
        case .idle, .preparing, .starting, .finishing:
            break
        }
    }

    func cancelRecording() {
        guard isRecording, let take else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.string("Discard this recording?")
        alert.informativeText = L10n.string("The recording will be deleted. This can't be undone.")
        alert.addButton(withTitle: L10n.string("Keep Recording"))
        alert.addButton(withTitle: L10n.string("Discard")).hasDestructiveAction = true
        alert.window.sharingType = .none
        // The capture keeps running behind the alert, so it may have ended by the time it is answered.
        guard alert.runModal() == .alertSecondButtonReturn, isRecording,
              self.take?.files.directory == take.files.directory else { return }
        state = .finishing
        clickMonitor.stop()
        removeStatusItem()
        overlayPanels.close()
        task = Task { [weak self] in
            await take.screen?.discard()
            await take.camera?.discard()
            Log.recording.notice("recording discarded")
            self?.reset()
        }
    }

    // MARK: - Stop

    func stopRecording() {
        stop()
    }

    private func stop(reason: StopReason = .requested, offersTimeline: Bool = true) {
        guard isRecording, let take else { return }
        freeSpaceTask?.cancel()
        state = .finishing
        clickMonitor.stop()
        removeStatusItem()
        overlayPanels.close()
        let name = take.name
        task = Task { [weak self] in
            var saved: [RecordedAsset] = []
            var keepsFiles = false
            do {
                // A screen movie that can't be finished must not take the camera and audio down with it.
                var screenResult: ScreenRecordingResult?
                var screenError: (any Error)?
                do {
                    screenResult = try await take.screen?.finish()
                } catch {
                    screenError = error
                }
                let cameraResult = await take.camera?.finish(atHostTime: screenResult?.endTime)
                guard let self, let editor = self.editor else {
                    Log.recording.error("recording finished without a project; kept at \(take.files.directory.path)")
                    return
                }
                let outcome = screenError != nil || screenResult?.wasCutShort == true ? StopReason.writerFailed : reason
                let wroteCamera = cameraResult?.wroteCamera ?? false
                let wroteMicrophone = screenResult?.wroteMicrophone ?? cameraResult?.wroteMicrophone ?? false
                let wroteSystemAudio = screenResult?.wroteSystemAudio ?? false
                var media: [RecordedMedia] = []
                if let screenResult { media.append(RecordedMedia(url: take.files.screen, kind: .screen, clicks: screenResult.clicks)) }
                if wroteCamera { media.append(RecordedMedia(url: take.files.camera, kind: .camera)) }
                if wroteMicrophone { media.append(RecordedMedia(url: take.files.microphone, kind: .microphone)) }
                if wroteSystemAudio { media.append(RecordedMedia(url: take.files.systemAudio, kind: .systemAudio)) }
                if media.isEmpty, let screenError { throw screenError }
                saved = try await editor.addRecordingToMedia(media, name: name)
                var missing: [String] = []
                if take.screen != nil, screenResult == nil { missing.append(L10n.string("screen")) }
                if take.camera != nil, !wroteCamera { missing.append(L10n.string("camera")) }
                if take.plan.microphoneID != nil, !wroteMicrophone { missing.append(L10n.string("microphone")) }
                if take.plan.recordsSystemAudio, !wroteSystemAudio { missing.append(L10n.string("system audio")) }
                reportSaved(saved.map(\.asset), editor: editor, reason: outcome, missing: missing)
                // A file whose writer failed may still hold recoverable media, so it is never deleted with the take.
                if !(await RecordingTakeStore.remainingMedia(in: take.files)).isEmpty {
                    keepsFiles = true
                    await rescue(
                        directory: take.files.directory,
                        name: name,
                        title: L10n.string("Part of the recording couldn't be added to the project."),
                        after: RecordingFileError.unfinished
                    )
                }
            } catch {
                // Whatever is still readable is kept, even when the take couldn't be finished or installed.
                if await RecordingTakeStore.readableMedia(in: take.files).isEmpty {
                    self?.report(error)
                } else {
                    keepsFiles = true
                    await self?.rescue(directory: take.files.directory, name: name, after: error)
                }
            }
            self?.reset(removingFiles: !keepsFiles)
            if offersTimeline, !saved.isEmpty {
                self?.offerAddToTimeline(saved)
            }
        }
    }

    private func offerAddToTimeline(_ recording: [RecordedAsset]) {
        guard let editor else { return }
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = L10n.string("Add the recording to the timeline?")
        alert.informativeText = L10n.string(
            "The clips are placed at the playhead on new tracks, with the camera over the screen and the audio linked."
        )
        alert.addButton(withTitle: L10n.string("Add to Timeline"))
        alert.addButton(withTitle: L10n.string("Not Now"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        editor.addClipsWithSettingsCheck(assets: recording.map(\.asset)) { [weak editor] in
            editor?.addRecordingToTimeline(recording)
        }
    }

    private func reportSaved(_ assets: [MediaAsset], editor: EditorViewModel, reason: StopReason, missing: [String]) {
        guard let first = assets.first else { return }
        editor.showMediaPanelMediaTab()
        editor.mediaPanelRevealAssetId = first.id
        if reason == .sourceUnavailable {
            editor.mediaPanelToast = MediaPanelToast(
                message: L10n.string("Recording stopped because the display or window is no longer available. Saved \(first.name)."),
                kind: .warning
            )
        } else if reason == .cameraUnavailable {
            editor.mediaPanelToast = MediaPanelToast(
                message: L10n.string("Recording stopped because the camera is no longer available. Saved \(first.name)."),
                kind: .warning
            )
        } else if reason == .writerFailed {
            editor.mediaPanelToast = MediaPanelToast(
                message: L10n.string("Recording stopped because its file could not be written. Saved what was captured as \(first.name)."),
                kind: .warning
            )
        } else if reason == .lowDiskSpace {
            editor.mediaPanelToast = MediaPanelToast(
                message: L10n.string("Recording stopped because the disk is almost full. Saved \(first.name)."),
                kind: .warning
            )
        } else if !missing.isEmpty {
            editor.mediaPanelToast = MediaPanelToast(
                message: L10n.string("Recorded \(first.name), but nothing was captured from: \(missing.formatted(.list(type: .and)))."),
                kind: .warning
            )
        } else {
            editor.mediaPanelToast = MediaPanelToast(message: L10n.string("Recorded \(first.name)."), kind: .success)
        }
        Log.recording.notice("recording saved assets=\(assets.count) duration=\(first.duration)")
    }

    private func fail(_ error: any Error) {
        report(error)
        reset()
    }

    private func report(_ error: any Error) {
        Log.recording.error("recording failed: \(Log.detail(error))")
        editor?.mediaPanelToast = MediaPanelToast(
            message: L10n.string("Recording failed: \(error.localizedDescription)")
        )
    }

    private func reset(removingFiles: Bool = true) {
        if removingFiles, let directory = take?.files.directory {
            Task { await RecordingTakeStore.remove(directory) }
        }
        freeSpaceTask?.cancel()
        freeSpaceTask = nil
        take = nil
        state = .idle
        clickMonitor.stop()
        removeStatusItem()
        overlayPanels.close()
        if Self.active === self { Self.active = nil }
    }

    // MARK: - Menu bar item

    private func showStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let title = L10n.string("Stop Recording")
        item.button?.image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: title)
        item.button?.toolTip = title
        item.button?.target = self
        item.button?.action = #selector(stopFromStatusItem(_:))
        statusItem = item
    }

    private func removeStatusItem() {
        guard let statusItem else { return }
        NSStatusBar.system.removeStatusItem(statusItem)
        self.statusItem = nil
    }

    @objc private func stopFromStatusItem(_ sender: Any?) {
        stopRecording()
    }
}

extension ScreenRecordingController: SCContentSharingPickerObserver {
    nonisolated func contentSharingPicker(
        _ picker: SCContentSharingPicker,
        didUpdateWith filter: SCContentFilter,
        for stream: SCStream?
    ) {
        let source = ScreenRecordingSource(filter: filter)
        Task { @MainActor in finishChoosingScreen(source) }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in finishChoosingScreen(nil) }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        Task { @MainActor in
            guard isChoosingScreen else { return }
            finishChoosingScreen(nil)
            report(error)
        }
    }
}
