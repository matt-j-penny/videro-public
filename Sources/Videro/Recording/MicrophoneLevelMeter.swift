import Accelerate
import AVFoundation
import Observation
import SwiftUI

/// A rolling bar display of one microphone's input level, for checking the microphone works before recording.
struct MicrophoneLevelMeter: View {
    let monitor: MicrophoneLevelMonitor

    var body: some View {
        HStack(alignment: .center, spacing: AppTheme.Spacing.xxs) {
            ForEach(Array(monitor.levels.enumerated()), id: \.offset) { _, level in
                Capsule()
                    .fill(level > 0.9 ? AppTheme.Status.errorColor : AppTheme.Status.successColor)
                    .frame(
                        width: AppTheme.ComponentSize.recordingMeterBarWidth,
                        height: max(
                            AppTheme.ComponentSize.recordingMeterBarWidth,
                            CGFloat(level) * AppTheme.ComponentSize.recordingMeterHeight
                        )
                    )
            }
        }
        .frame(height: AppTheme.ComponentSize.recordingMeterHeight)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityLabel(L10n.string("Microphone Level"))
    }
}

/// Runs the setup panel's microphone check. The recording controller owns it so a take can release the microphone first.
@MainActor @Observable
final class MicrophoneLevelMonitor {
    static let barCount = 32
    /// Levels are committed at most this often, so the meter doesn't redraw for every audio buffer.
    static let updateInterval = 0.05

    private(set) var levels = [Float](repeating: 0, count: barCount)

    @ObservationIgnored private let capture = SharedCaptureSession()
    @ObservationIgnored private let queue = DispatchQueue(label: "com.videro.recording.microphone-meter", qos: .userInitiated)
    @ObservationIgnored private var output: MicrophoneLevelOutput?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var deviceID: String?
    @ObservationIgnored private var pendingPeak: Float = 0
    @ObservationIgnored private var lastCommit = Date.distantPast

    func monitor(deviceID: String?) {
        guard deviceID != self.deviceID else { return }
        self.deviceID = deviceID
        levels = [Float](repeating: 0, count: Self.barCount)
        pendingPeak = 0
        task?.cancel()
        let capture = capture
        let queue = queue
        let output = deviceID == nil ? nil : MicrophoneLevelOutput { [weak self] level in
            Task { @MainActor in self?.receive(level, from: deviceID) }
        }
        self.output = output
        task = Task {
            if deviceID != nil {
                guard await AVCaptureDevice.requestAccess(for: .audio) else { return }
            }
            guard !Task.isCancelled else { return }
            queue.async { Self.configure(capture.session, deviceID: deviceID, output: output) }
        }
    }

    /// Returns once the microphone is released. Work queued before it runs first, so nothing restarts the session after.
    func stop() async {
        deviceID = nil
        task?.cancel()
        task = nil
        output = nil
        levels = [Float](repeating: 0, count: Self.barCount)
        let capture = capture
        await withCheckedContinuation { continuation in
            queue.async {
                Self.configure(capture.session, deviceID: nil, output: nil)
                continuation.resume()
            }
        }
    }

    private nonisolated static func configure(_ session: AVCaptureSession, deviceID: String?, output: MicrophoneLevelOutput?) {
        session.beginConfiguration()
        session.inputs.forEach(session.removeInput)
        session.outputs.forEach(session.removeOutput)
        if let deviceID, let output,
           let device = AVCaptureDevice(uniqueID: deviceID),
           let input = try? AVCaptureDeviceInput(device: device) {
            let audioOutput = AVCaptureAudioDataOutput()
            audioOutput.setSampleBufferDelegate(output, queue: output.queue)
            if session.canAddInput(input), session.canAddOutput(audioOutput) {
                session.addInput(input)
                session.addOutput(audioOutput)
            }
        }
        session.commitConfiguration()
        if session.inputs.isEmpty {
            session.stopRunning()
        } else if !session.isRunning {
            session.startRunning()
        }
    }

    private func receive(_ level: Float, from deviceID: String?) {
        guard deviceID == self.deviceID else { return }
        pendingPeak = max(pendingPeak, level)
        let now = Date.now
        guard now.timeIntervalSince(lastCommit) >= Self.updateInterval else { return }
        lastCommit = now
        levels.removeFirst()
        levels.append(pendingPeak)
        pendingPeak = 0
    }
}

private final class MicrophoneLevelOutput: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, Sendable {
    let queue = DispatchQueue(label: "com.videro.recording.microphone-meter.samples", qos: .userInitiated)
    private let onLevel: @Sendable (Float) -> Void

    init(onLevel: @escaping @Sendable (Float) -> Void) {
        self.onLevel = onLevel
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        onLevel(MicrophoneLevel.normalized(peak: MicrophoneLevel.peak(of: sampleBuffer)))
    }
}

enum MicrophoneLevel {
    /// Quieter than this reads as silence on the meter.
    static let floorDecibels: Float = -50

    /// Maps a linear peak (0...1) onto the meter's 0...1 range on a decibel scale.
    static func normalized(peak: Float) -> Float {
        guard peak.isFinite, peak > 0 else { return 0 }
        let decibels = 20 * log10(min(peak, 1))
        return min(1, max(0, (decibels - floorDecibels) / -floorDecibels))
    }

    static func peak(of sampleBuffer: CMSampleBuffer) -> Float {
        guard let description = CMSampleBufferGetFormatDescription(sampleBuffer),
              let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee else { return 0 }
        let isFloat = format.mFormatFlags & kAudioFormatFlagIsFloat != 0
        var peak: Float = 0
        try? sampleBuffer.withAudioBufferList { buffers, _ in
            for buffer in buffers {
                guard let data = buffer.mData else { continue }
                let byteCount = Int(buffer.mDataByteSize)
                switch (isFloat, format.mBitsPerChannel) {
                case (true, 32):
                    let samples = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: byteCount / 4)
                    peak = max(peak, vDSP.maximumMagnitude(samples))
                case (false, 16):
                    let samples = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Int16.self), count: byteCount / 2)
                    peak = max(peak, Float(samples.reduce(0) { max($0, $1.magnitude) }) / Float(Int16.max))
                case (false, 32):
                    let samples = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Int32.self), count: byteCount / 4)
                    peak = max(peak, Float(samples.reduce(0) { max($0, $1.magnitude) }) / Float(Int32.max))
                default:
                    break
                }
            }
        }
        return peak
    }
}
