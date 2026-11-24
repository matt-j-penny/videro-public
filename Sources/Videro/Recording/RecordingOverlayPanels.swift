import AppKit
import SwiftUI

/// The floating controls and camera preview shown while a recording is in progress.
@MainActor
final class RecordingOverlayPanels {
    private var controls: NSPanel?
    private var camera: NSPanel?

    func show(recording: ScreenRecordingController, camera: SharedCaptureSession?) {
        close()
        guard let screen = NSScreen.main?.visibleFrame else { return }
        let inset = AppTheme.ComponentSize.recordingOverlayInset

        let controls = Self.makePanel(content: RecordingControlsView(recording: recording))
        controls.setFrameOrigin(NSPoint(x: screen.midX - controls.frame.width / 2, y: screen.minY + inset))
        controls.orderFrontRegardless()
        self.controls = controls

        guard let session = camera else { return }
        let camera = Self.makePanel(content: RecordingCameraPreview(session: session), isResizable: true)
        camera.contentAspectRatio = NSSize(
            width: AppTheme.ComponentSize.recordingCameraPreviewWidth,
            height: AppTheme.ComponentSize.recordingCameraPreviewHeight
        )
        camera.contentMinSize = NSSize(
            width: AppTheme.ComponentSize.recordingCameraPreviewWidth / 2,
            height: AppTheme.ComponentSize.recordingCameraPreviewHeight / 2
        )
        camera.contentMaxSize = NSSize(
            width: AppTheme.ComponentSize.recordingCameraPreviewWidth * 4,
            height: AppTheme.ComponentSize.recordingCameraPreviewHeight * 4
        )
        camera.setFrameOrigin(NSPoint(x: screen.maxX - camera.frame.width - inset, y: screen.minY + inset))
        camera.orderFrontRegardless()
        self.camera = camera
    }

    func close() {
        controls?.close()
        controls = nil
        closeCamera()
    }

    func closeCamera() {
        camera?.close()
        camera = nil
    }

    private static func makePanel(content: some View, isResizable: Bool = false) -> NSPanel {
        let host = NSHostingView(rootView: content)
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: host.fittingSize),
            styleMask: isResizable ? [.borderless, .nonactivatingPanel, .resizable] : [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.contentView = host
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        // Keeps the overlays out of the recording they control.
        panel.sharingType = .none
        return panel
    }
}

private struct RecordingControlsView: View {
    let recording: ScreenRecordingController

    var body: some View {
        let isPaused = recording.isPaused
        HStack(spacing: AppTheme.Spacing.md) {
            Circle()
                .fill(isPaused ? AppTheme.Text.mutedColor : AppTheme.Status.errorColor)
                .frame(width: AppTheme.Spacing.smMd, height: AppTheme.Spacing.smMd)
            RecordingElapsedText(state: recording.state)
                .font(.system(size: AppTheme.FontSize.md, weight: AppTheme.FontWeight.medium).monospacedDigit())
                .foregroundStyle(AppTheme.Text.primaryColor)
                .frame(minWidth: AppTheme.ComponentSize.recordingTimerMinWidth, alignment: .leading)
            iconButton(
                isPaused ? "play.fill" : "pause.fill",
                label: isPaused ? L10n.string("Resume Recording") : L10n.string("Pause Recording"),
                action: recording.togglePause
            )
            Button(action: recording.stopRecording) {
                Image(systemName: "stop.fill")
            }
            .buttonStyle(.capsule(.prominent, size: .regular))
            .accessibilityLabel(L10n.string("Stop Recording"))
            .help(L10n.string("Stop Recording"))
            iconButton("trash", label: L10n.string("Discard Recording"), action: recording.cancelRecording)
        }
        .padding(.horizontal, AppTheme.Spacing.lgXl)
        .padding(.vertical, AppTheme.Spacing.md)
        .themedSurface(AppTheme.Background.raisedColor, cornerRadius: AppTheme.Radius.xl)
    }

    private func iconButton(_ systemName: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: AppTheme.FontSize.md))
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .frame(width: AppTheme.IconSize.lgXl, height: AppTheme.IconSize.lgXl)
                .contentShape(Rectangle())
                .hoverHighlight()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }
}

/// Fills its panel, which the user resizes by dragging the grip in its corner.
private struct RecordingCameraPreview: View {
    let session: SharedCaptureSession

    var body: some View {
        CameraPreviewView(recordingSession: session)
            .frame(
                minWidth: AppTheme.ComponentSize.recordingCameraPreviewWidth / 2,
                idealWidth: AppTheme.ComponentSize.recordingCameraPreviewWidth,
                maxWidth: .infinity,
                minHeight: AppTheme.ComponentSize.recordingCameraPreviewHeight / 2,
                idealHeight: AppTheme.ComponentSize.recordingCameraPreviewHeight,
                maxHeight: .infinity
            )
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: AppTheme.FontSize.xs, weight: AppTheme.FontWeight.semibold))
                    .foregroundStyle(Color(AppTheme.MediaOverlay.primary))
                    .frame(width: AppTheme.IconSize.md, height: AppTheme.IconSize.md)
                    .background(Color(AppTheme.MediaOverlay.background).opacity(AppTheme.Opacity.strong), in: Circle())
                    .overlay { WindowResizeGrip() }
                    .padding(AppTheme.Spacing.sm)
                    .accessibilityLabel(L10n.string("Resize Preview"))
                    .help(L10n.string("Drag to resize"))
            }
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.lg, style: .continuous))
    }
}

/// Resizes its window from the bottom-right corner, keeping the window's aspect ratio and size limits.
private struct WindowResizeGrip: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowResizeGripView { WindowResizeGripView() }
    func updateNSView(_ view: WindowResizeGripView, context: Context) {}
}

private final class WindowResizeGripView: NSView {
    private var startFrame = NSRect.zero
    private var startMouse = NSPoint.zero

    override var mouseDownCanMoveWindow: Bool { false }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .frameResize(position: .bottomRight, directions: .all))
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        startFrame = window.frame
        startMouse = NSEvent.mouseLocation
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, startFrame.width > 0, startFrame.height > 0 else { return }
        let aspectRatio = startFrame.width / startFrame.height
        let requested = startFrame.width + NSEvent.mouseLocation.x - startMouse.x
        let width = min(max(requested, window.contentMinSize.width), window.contentMaxSize.width)
        let height = width / aspectRatio
        // The top-left corner stays put while the bottom-right follows the pointer.
        window.setFrame(
            NSRect(x: startFrame.minX, y: startFrame.maxY - height, width: width, height: height),
            display: true
        )
    }
}
