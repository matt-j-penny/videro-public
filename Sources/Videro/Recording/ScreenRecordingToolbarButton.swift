import AppKit
import SwiftUI

struct ScreenRecordingToolbarButton: View {
    @Bindable var recording: ScreenRecordingController

    var body: some View {
        let state = recording.state
        let help = recording.isRecording ? L10n.string("Stop Recording") : L10n.string("Record")
        Button(action: recording.toggle) {
            HStack(spacing: AppTheme.Spacing.xs) {
                Image(systemName: recording.isRecording ? "stop.circle.fill" : "record.circle")
                    .font(.system(size: AppTheme.FontSize.md))
                    .foregroundStyle(recording.isRecording ? AppTheme.Status.errorColor : AppTheme.Text.secondaryColor)
                    .frame(width: AppTheme.IconSize.mdLg, height: AppTheme.IconSize.mdLg)
                if recording.isRecording {
                    RecordingElapsedText(state: state)
                        .font(.system(size: AppTheme.FontSize.sm).monospacedDigit())
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                        .padding(.trailing, AppTheme.Spacing.xs)
                }
            }
            .contentShape(Rectangle())
            .hoverHighlight(isActive: recording.isRecording || recording.isSetupPresented)
        }
        .buttonStyle(.plain)
        .disabled(state == .preparing || state == .starting || state == .finishing)
        .accessibilityLabel(help)
        .hoverTooltip(help)
        .popover(isPresented: $recording.isSetupPresented, arrowEdge: .bottom) {
            ScreenRecordingSetupView(recording: recording)
        }
    }
}

/// A running timer while recording, and the frozen elapsed time while paused.
struct RecordingElapsedText: View {
    let state: ScreenRecordingController.State

    var body: some View {
        switch state {
        case .recording(let since):
            Text(since, style: .timer)
        case .paused(let elapsed):
            Text(verbatim: Duration.seconds(elapsed).formatted(.time(pattern: .minuteSecond)))
        case .idle, .preparing, .starting, .finishing:
            EmptyView()
        }
    }
}

private struct ScreenRecordingSetupView: View {
    @Bindable var recording: ScreenRecordingController

    /// Below this, a long recording risks running out of disk space.
    private static let lowFreeSpaceBytes: Int64 = 10_000_000_000

    var body: some View {
        let mode = recording.mode
        VStack(alignment: .leading, spacing: AppTheme.Spacing.mdLg) {
            Text(L10n.string("New Recording"))
                .font(.system(size: AppTheme.FontSize.md, weight: AppTheme.FontWeight.semibold))
                .foregroundStyle(AppTheme.Text.primaryColor)

            Picker(String(), selection: $recording.mode) {
                Text(L10n.string("Screen + Camera")).tag(RecordingMode.screenAndCamera)
                Text(L10n.string("Screen")).tag(RecordingMode.screenOnly)
                Text(L10n.string("Camera")).tag(RecordingMode.cameraOnly)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if mode.includesScreen {
                row(L10n.string("Screen"), systemImage: "display") {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Text(verbatim: screenSourceLabel)
                            .font(.system(size: AppTheme.FontSize.sm))
                            .foregroundStyle(recording.screenSource == nil ? AppTheme.Text.mutedColor : AppTheme.Text.primaryColor)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button(recording.screenSource == nil ? L10n.string("Choose…") : L10n.string("Change…"), action: recording.chooseScreen)
                            .buttonStyle(.capsule(.secondary))
                    }
                }
                if let size = recording.screenSource?.size {
                    detail(L10n.string("Records at \(size.width) × \(size.height)"))
                }
            }

            if mode.includesCamera {
                if recording.cameraID != nil {
                    CameraPreviewView(capture: recording.cameraPreview.capture)
                        .frame(height: AppTheme.ComponentSize.recordingSetupPreviewHeight)
                        .frame(maxWidth: .infinity)
                        .background(AppTheme.Background.previewCanvasColor)
                        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous))
                }
                devicePicker(
                    L10n.string("Camera"),
                    systemImage: "video",
                    selection: $recording.cameraID,
                    devices: recording.cameras,
                    allowsOff: false
                )
                // Only resolutions the selected camera reports are offered.
                if let quality = recording.effectiveCameraQuality {
                    row(L10n.string("Resolution"), systemImage: "aspectratio") {
                        Picker(String(), selection: Binding(get: { quality }, set: { recording.cameraQuality = $0 })) {
                            ForEach(recording.supportedCameraQualities) { supported in
                                Text(verbatim: supported.rawValue).tag(supported)
                            }
                        }
                    }
                    detail(L10n.string("Records at \(quality.resolution.width) × \(quality.resolution.height)"))
                } else if !recording.cameraResolutions.isEmpty {
                    detail(L10n.string("This camera has no standard resolution, so it records at its own default."))
                }
            }

            devicePicker(
                L10n.string("Microphone"),
                systemImage: "mic",
                selection: $recording.microphoneID,
                devices: recording.microphones,
                allowsOff: true
            )

            if let problem = recording.microphoneProblem {
                Label(ScreenRecordingController.message(for: problem), systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: AppTheme.FontSize.xs))
                    .foregroundStyle(AppTheme.Status.errorColor)
                    .fixedSize(horizontal: false, vertical: true)
            } else if recording.microphoneID != nil {
                MicrophoneLevelMeter(monitor: recording.microphoneLevels)
            }

            Toggle(isOn: $recording.capturesSystemAudio) {
                Label(L10n.string("System Audio"), systemImage: "speaker.wave.2")
                    .font(.system(size: AppTheme.FontSize.sm))
                    .foregroundStyle(AppTheme.Text.secondaryColor)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(!mode.includesScreen)

            Text(caption(for: mode))
                .font(.system(size: AppTheme.FontSize.xs))
                .foregroundStyle(AppTheme.Text.tertiaryColor)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                if let freeSpace = recording.freeSpaceBytes {
                    let isLow = freeSpace < Self.lowFreeSpaceBytes
                    Label(
                        L10n.string("\(freeSpace.formatted(.byteCount(style: .file))) free"),
                        systemImage: isLow ? "exclamationmark.triangle.fill" : "internaldrive"
                    )
                    .font(.system(size: AppTheme.FontSize.xs))
                    .foregroundStyle(isLow ? AppTheme.Status.errorColor : AppTheme.Text.tertiaryColor)
                }
                Spacer()
                Button(L10n.string("Record"), action: recording.startRecording)
                    .buttonStyle(.capsule(.prominent, size: .regular))
                    .keyboardShortcut(.defaultAction)
                    .disabled(
                        (mode.includesScreen && recording.screenSource == nil)
                            || (mode == .cameraOnly && recording.cameraID == nil)
                    )
            }
        }
        .padding(AppTheme.Spacing.lgXl)
        .frame(width: AppTheme.ComponentSize.recordingSetupWidth)
        .onAppear(perform: recording.refreshSetup)
    }

    private var screenSourceLabel: String {
        switch recording.screenSource?.content {
        case .display(let displayID):
            NSScreen.screens.first {
                $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID == displayID
            }?.localizedName ?? L10n.string("Display")
        case .window(let application, let title):
            [application, title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
        case .other:
            L10n.string("Selected Content")
        case nil:
            L10n.string("Not Chosen")
        }
    }

    private func caption(for mode: RecordingMode) -> String {
        switch mode {
        case .screenAndCamera:
            L10n.string("Screen, camera and audio are saved as separate clips that start together.")
        case .screenOnly:
            L10n.string("Screen and audio are saved as separate clips that start together.")
        case .cameraOnly:
            L10n.string("Camera and microphone are saved as separate clips that start together. System audio needs the screen.")
        }
    }

    private func detail(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: AppTheme.FontSize.xs))
            .foregroundStyle(AppTheme.Text.tertiaryColor)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func row(_ title: String, systemImage: String, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: AppTheme.Spacing.smMd) {
            Label(title, systemImage: systemImage)
                .font(.system(size: AppTheme.FontSize.sm))
                .foregroundStyle(AppTheme.Text.secondaryColor)
            Spacer(minLength: AppTheme.Spacing.smMd)
            control()
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: AppTheme.ComponentSize.recordingDevicePickerWidth)
        }
    }

    private func devicePicker(
        _ title: String,
        systemImage: String,
        selection: Binding<String?>,
        devices: [RecordingDevice],
        allowsOff: Bool
    ) -> some View {
        row(title, systemImage: systemImage) {
            Picker(String(), selection: selection) {
                if allowsOff {
                    Text(L10n.string("Off")).tag(String?.none)
                } else if selection.wrappedValue == nil {
                    Text(L10n.string("None Connected")).tag(String?.none)
                }
                // A remembered device that is unplugged stays listed so the choice isn't silently dropped.
                if let id = selection.wrappedValue, !devices.contains(where: { $0.id == id }) {
                    Text(L10n.string("Not Connected")).tag(String?.some(id))
                }
                ForEach(devices) { device in
                    Text(verbatim: device.name).tag(String?.some(device.id))
                }
            }
        }
    }
}
