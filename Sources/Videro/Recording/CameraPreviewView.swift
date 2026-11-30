import AVFoundation
import SwiftUI

/// Runs the setup panel's camera preview. The recording controller owns it so a take can release the camera first.
@MainActor
final class CameraPreviewMonitor {
    let capture = SharedCaptureSession()
    private let queue = DispatchQueue(label: "com.videro.recording.camera-preview", qos: .userInitiated)
    private var task: Task<Void, Never>?
    private var deviceID: String?

    func show(deviceID: String?) {
        guard deviceID != self.deviceID else { return }
        self.deviceID = deviceID
        task?.cancel()
        let capture = capture
        let queue = queue
        task = Task {
            if deviceID != nil {
                guard await AVCaptureDevice.requestAccess(for: .video) else { return }
            }
            guard !Task.isCancelled else { return }
            queue.async { Self.configure(capture.session, deviceID: deviceID) }
        }
    }

    /// Returns once the camera is released. Work queued before it runs first, so nothing restarts the session after.
    func stop() async {
        deviceID = nil
        task?.cancel()
        task = nil
        let capture = capture
        await withCheckedContinuation { continuation in
            queue.async {
                Self.configure(capture.session, deviceID: nil)
                continuation.resume()
            }
        }
    }

    private nonisolated static func configure(_ session: AVCaptureSession, deviceID: String?) {
        session.beginConfiguration()
        session.inputs.forEach(session.removeInput)
        if let deviceID,
           let device = AVCaptureDevice(uniqueID: deviceID),
           let input = try? AVCaptureDeviceInput(device: device),
           session.canAddInput(input) {
            session.addInput(input)
        }
        session.commitConfiguration()
        if session.inputs.isEmpty {
            session.stopRunning()
        } else if !session.isRunning {
            session.startRunning()
        }
    }
}

/// A live, mirrored view of a capture session that something else runs.
struct CameraPreviewView: NSViewRepresentable {
    let capture: SharedCaptureSession

    func makeNSView(context: Context) -> CameraPreviewNSView {
        CameraPreviewNSView(capture: capture)
    }

    func updateNSView(_ view: CameraPreviewNSView, context: Context) {}
}

final class CameraPreviewNSView: NSView {
    private let previewLayer: AVCaptureVideoPreviewLayer

    init(capture: SharedCaptureSession) {
        previewLayer = AVCaptureVideoPreviewLayer(session: capture.session)
        super.init(frame: .zero)
        wantsLayer = true
        previewLayer.videoGravity = .resizeAspectFill
        previewLayer.setAffineTransform(CGAffineTransform(scaleX: -1, y: 1))
        layer?.addSublayer(previewLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.bounds = bounds
        previewLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }
}
