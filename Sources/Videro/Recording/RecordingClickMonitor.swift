import AppKit
import CoreMedia

/// Watches mouse clicks anywhere on screen while a take records. Mouse monitoring needs no extra permission.
@MainActor
final class RecordingClickMonitor {
    typealias Handler = @MainActor @Sendable (_ hostTime: CMTime, _ location: CGPoint, _ button: RecordedClick.Button, _ count: Int) -> Void

    private var monitors: [Any] = []

    func start(_ handler: @escaping Handler) {
        stop()
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { event in
            MainActor.assumeIsolated { Self.report(event, to: handler) }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { event in
            MainActor.assumeIsolated {
                // Videro's own recording controls are hidden from the capture, so clicks on them aren't part of it.
                if event.window?.sharingType != NSWindow.SharingType.none { Self.report(event, to: handler) }
            }
            return event
        }) {
            monitors.append(local)
        }
    }

    func stop() {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []
    }

    private static func report(_ event: NSEvent, to handler: Handler) {
        guard let location = event.cgEvent?.location else { return }
        let button: RecordedClick.Button = switch event.type {
        case .leftMouseDown: .left
        case .rightMouseDown: .right
        default: .other
        }
        // Event timestamps and the capture's host clock both count from boot.
        handler(CMTime(seconds: event.timestamp, preferredTimescale: 1_000_000_000), location, button, event.clickCount)
    }
}
