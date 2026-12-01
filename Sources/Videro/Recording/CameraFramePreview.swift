import AVFoundation
import SwiftUI

/// Shows the frames a camera recorder already receives, so a preview never adds a consumer to the recording session.
struct CameraFrameFeed: @unchecked Sendable {
    // Only the recorder's serial queue enqueues; the view only lays the layer out.
    let layer = AVSampleBufferDisplayLayer()

    func show(_ sampleBuffer: CMSampleBuffer) {
        let renderer = layer.sampleBufferRenderer
        if renderer.status == .failed { renderer.flush() }
        guard renderer.isReadyForMoreMediaData else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true) as? [NSMutableDictionary] {
            attachments.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        renderer.enqueue(sampleBuffer)
    }
}

/// A mirrored live view of a recording camera.
struct CameraFramePreview: NSViewRepresentable {
    let feed: CameraFrameFeed

    func makeNSView(context: Context) -> CameraFramePreviewNSView {
        CameraFramePreviewNSView(feed: feed)
    }

    func updateNSView(_ view: CameraFramePreviewNSView, context: Context) {}
}

final class CameraFramePreviewNSView: NSView {
    private let frameLayer: AVSampleBufferDisplayLayer

    init(feed: CameraFrameFeed) {
        frameLayer = feed.layer
        super.init(frame: .zero)
        wantsLayer = true
        frameLayer.videoGravity = .resizeAspectFill
        frameLayer.setAffineTransform(CGAffineTransform(scaleX: -1, y: 1))
        layer?.addSublayer(frameLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frameLayer.bounds = bounds
        frameLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }
}
