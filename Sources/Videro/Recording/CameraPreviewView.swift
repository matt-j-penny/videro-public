import AVFoundation
import SwiftUI

/// A live, mirrored view of one camera. Given a device it runs its own capture session; given a recording's session it
/// shows that instead, so the camera isn't opened twice.
struct CameraPreviewView: NSViewRepresentable {
    var deviceID: String?
    var recordingSession: SharedCaptureSession?

    func makeNSView(context: Context) -> CameraPreviewNSView {
        CameraPreviewNSView()
    }

    func updateNSView(_ view: CameraPreviewNSView, context: Context) {
        view.recordingSession = recordingSession
        view.deviceID = recordingSession == nil ? deviceID : nil
    }

    static func dismantleNSView(_ view: CameraPreviewNSView, coordinator: ()) {
        view.deviceID = nil
    }
}

final class CameraPreviewNSView: NSView {
    private let preview = SharedCaptureSession()
    private let queue = DispatchQueue(label: "com.videro.recording.camera-preview", qos: .userInitiated)
    private let previewLayer: AVCaptureVideoPreviewLayer
    private var task: Task<Void, Never>?

    var deviceID: String? {
        didSet {
            if deviceID != oldValue { reconfigure() }
        }
    }

    var recordingSession: SharedCaptureSession? {
        didSet {
            guard recordingSession?.session !== oldValue?.session else { return }
            previewLayer.session = recordingSession?.session ?? preview.session
            mirrorPreview()
        }
    }

    init() {
        previewLayer = AVCaptureVideoPreviewLayer(session: preview.session)
        previewLayer.videoGravity = .resizeAspectFill
        super.init(frame: .zero)
        layer = previewLayer
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func reconfigure() {
        let preview = preview
        let deviceID = deviceID
        let queue = queue
        task?.cancel()
        task = Task { [weak self] in
            if deviceID != nil {
                guard await AVCaptureDevice.requestAccess(for: .video) else { return }
            }
            guard !Task.isCancelled else { return }
            queue.async {
                let session = preview.session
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
                Task { @MainActor in self?.mirrorPreview() }
            }
        }
    }

    private func mirrorPreview() {
        guard let connection = previewLayer.connection, connection.isVideoMirroringSupported else { return }
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = true
    }
}
