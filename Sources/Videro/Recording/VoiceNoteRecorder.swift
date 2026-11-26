import Accelerate
import AVFoundation
import CoreAudio
import Synchronization

/// Captures the default microphone into memory for a short spoken note.
actor VoiceNoteRecorder {
    struct Capture: Sendable {
        let samples: [Float]
        let sampleRate: Int
    }

    enum RecorderError: LocalizedError {
        case microphoneDenied
        case noInput

        var errorDescription: String? {
            switch self {
            case .microphoneDenied: "Microphone access is denied."
            case .noInput: "No microphone input is available."
            }
        }
    }

    static let maximumDuration: Double = 180

    private let engine = AVAudioEngine()
    private let buffer = SampleBuffer()
    private var sampleRate = 0
    private var isRunning = false

    /// Records from `deviceID` (a Core Audio device UID), or the system default when it is nil or not connected.
    /// `onLevel` receives each buffer's loudness, 0...1, on the audio thread.
    func start(deviceID: String?, onLevel: @escaping @Sendable (Float) -> Void) async throws {
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw RecorderError.microphoneDenied }
        try Task.checkCancellation()
        let input = engine.inputNode
        if let deviceID { select(deviceUID: deviceID, on: input) }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw RecorderError.noInput }
        buffer.reset(limit: Int(format.sampleRate * Self.maximumDuration))
        input.installTap(onBus: 0, bufferSize: 4096, format: format, block: Self.tap(into: buffer, onLevel: onLevel))
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        sampleRate = Int(format.sampleRate)
        isRunning = true
    }

    func stop() -> Capture {
        if isRunning {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            isRunning = false
        }
        return Capture(samples: buffer.take(), sampleRate: sampleRate)
    }

    private func select(deviceUID: String, on input: AVAudioInputNode) {
        guard var device = Self.audioDeviceID(uid: deviceUID), let unit = input.audioUnit else {
            Log.recording.notice("voice note microphone unavailable, using system default")
            return
        }
        let status = AudioUnitSetProperty(
            unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
            &device, UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        if status != noErr {
            Log.recording.error("voice note microphone select failed status=\(status), using system default")
        }
    }

    private nonisolated static func audioDeviceID(uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfUID = uid as CFString
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafePointer(to: &cfUID) { uidPointer in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject), &address,
                UInt32(MemoryLayout<CFString>.size), uidPointer, &size, &device
            )
        }
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    // Built outside the actor so the audio thread never runs an actor-isolated closure.
    private nonisolated static func tap(
        into buffer: SampleBuffer,
        onLevel: @escaping @Sendable (Float) -> Void
    ) -> AVAudioNodeTapBlock {
        { pcm, _ in
            guard let channel = pcm.floatChannelData?[0], pcm.frameLength > 0 else { return }
            let samples = UnsafeBufferPointer(start: channel, count: Int(pcm.frameLength))
            buffer.append(samples)
            var rms: Float = 0
            vDSP_rmsqv(channel, 1, &rms, vDSP_Length(pcm.frameLength))
            onLevel(level(rms: rms))
        }
    }

    /// Maps RMS to 0...1 across the speech range, linear in decibels.
    nonisolated static func level(rms: Float) -> Float {
        let floor = AppTheme.TimelineMarker.voiceLevelFloorDb
        let db = 20 * log10(max(rms, .leastNormalMagnitude))
        return min(1, max(0, (db - floor) / -floor))
    }
}

final class SampleBuffer: Sendable {
    private let storage = Mutex<(samples: [Float], limit: Int)>(([], 0))

    func reset(limit: Int) {
        storage.withLock { $0 = ([], max(0, limit)) }
    }

    func append(_ samples: UnsafeBufferPointer<Float>) {
        storage.withLock { state in
            let room = state.limit - state.samples.count
            guard room > 0 else { return }
            state.samples.append(contentsOf: samples.prefix(room))
        }
    }

    func take() -> [Float] {
        storage.withLock { state in
            defer { state.samples = [] }
            return state.samples
        }
    }
}
