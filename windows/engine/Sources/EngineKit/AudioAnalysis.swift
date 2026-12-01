import Foundation
import VideroCore

/// `{"callback":"speechActivity","id":…,"path":…}`: Silero speech spans over the whole file in source seconds,
/// its 32 ms cell count, and its waveform peaks normalized like the Mac's (0 = full scale, 1 = -50 dB or quieter).
struct SpeechActivityCallback: Encodable, Equatable {
    var callback = "speechActivity"
    var id: Int
    var path: String
}

struct SpeechActivityReply: Decodable {
    var chunkCount: Int?
    var segments: [SpeechActivity.Span]?
    var waveform: [Float]?
    var error: String?
}

/// `{"callback":"loudness",…}`: the Mac's loudness envelope (log1p(RMS × 100) of 16 kHz mono per hop) over a source span.
struct LoudnessCallback: Encodable, Equatable {
    var callback = "loudness"
    var id: Int
    var path: String
    var startSeconds: Double
    var endSeconds: Double
}

struct LoudnessReply: Decodable {
    var hopSeconds: Double?
    var samples: [Float]?
    var error: String?
}

/// Why the host couldn't analyze a file. A missing speech model stops the tool; other failures leave that file unknown.
enum HostAudioFailure: Error {
    case speechModelMissing
    case unreadable(String)
}

extension HostLink {
    static let speechModelMissingMessage = "Silence detection needs Videro's on-device speech model, which isn't downloaded. Ask the user to download it from the Agent panel, then try again."

    func speechActivity(path: String, requestId: Int) throws -> (analysis: SpeechActivity.Analysis, waveform: [Float]) {
        let reply: SpeechActivityReply = try call(SpeechActivityCallback(id: requestId, path: path))
        if reply.error == "model_not_installed" { throw HostAudioFailure.speechModelMissing }
        if let error = reply.error { throw HostAudioFailure.unreadable(error) }
        guard let chunkCount = reply.chunkCount, chunkCount >= 0, let segments = reply.segments, let waveform = reply.waveform,
              segments.allSatisfy({ $0.start.isFinite && $0.end.isFinite }), waveform.allSatisfy(\.isFinite) else {
            throw HostAudioFailure.unreadable("the app returned no speech analysis")
        }
        return (SpeechActivity.Analysis(chunkCount: chunkCount, segments: segments), waveform)
    }

    func loudness(path: String, range: ClosedRange<Double>, requestId: Int) throws -> AudioEnvelope {
        let reply: LoudnessReply = try call(LoudnessCallback(id: requestId, path: path, startSeconds: range.lowerBound, endSeconds: range.upperBound))
        if let error = reply.error { throw HostAudioFailure.unreadable(error) }
        guard let hop = reply.hopSeconds, hop.isFinite, hop > 0, let samples = reply.samples, samples.allSatisfy(\.isFinite) else {
            throw HostAudioFailure.unreadable("the app returned no loudness")
        }
        return AudioEnvelope(hopSeconds: hop, samples: samples)
    }
}

/// Quiet non-speech cells per media file for one tool call, analyzed by the host on first use.
final class QuietSpeechMasks {
    private let host: HostLink
    private let requestId: Int
    private let mediaPath: (String) -> URL?
    private var masks: [String: [Bool]?] = [:]
    /// Files the host couldn't analyze, as "name (reason)".
    private(set) var unanalyzed: [String] = []

    init(host: HostLink, requestId: Int, mediaPath: @escaping (String) -> URL?) {
        self.host = host
        self.requestId = requestId
        self.mediaPath = mediaPath
    }

    func mask(for mediaRef: String) throws -> [Bool]? {
        if let known = masks[mediaRef] { return known }
        var mask: [Bool]?
        if let url = mediaPath(mediaRef) {
            do {
                let result = try host.speechActivity(path: url.path, requestId: requestId)
                mask = SpeechActivity.quietNonSpeechMask(speech: result.analysis.mask, waveform: result.waveform)
            } catch HostAudioFailure.speechModelMissing {
                throw ToolError(HostLink.speechModelMissingMessage)
            } catch HostAudioFailure.unreadable(let reason) {
                unanalyzed.append("\(url.lastPathComponent) (\(reason))")
            }
        }
        masks[mediaRef] = mask
        return mask
    }
}

extension Engine {
    /// The media file behind `mediaRef` when it's online.
    func onlineMediaURL(_ mediaRef: String) -> URL? {
        guard let entry = manifest.entries.first(where: { $0.id == mediaRef }),
              let url = projectURL.flatMap({ entry.expectedURL(projectURL: $0) }),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// The clip's loudness per timeline frame, or nil when its audio can't be read.
    func clipLoudness(_ clip: Clip, fps: Int, requestId: Int) throws -> (start: Int, frames: [Float])? {
        guard let range = ClipLoudness.sourceRange(of: clip, fps: fps), let url = onlineMediaURL(clip.mediaRef) else { return nil }
        do {
            return ClipLoudness.frames(of: clip, fps: fps, envelope: try host.loudness(path: url.path, range: range, requestId: requestId))
        } catch is HostAudioFailure {
            return nil
        }
    }

    func removeSilence(_ project: AgentProjectState, _ args: [String: Any], requestId: Int) throws -> AgentEdit {
        let request = try SilenceTools.removeSilenceRequest(project, args, defaults: .default)
        let quiet = QuietSpeechMasks(host: host, requestId: requestId, mediaPath: onlineMediaURL)
        do {
            var edit = try SilenceTools.removeSilence(project, request) {
                try DeadAirMaskResolver.removableMask(
                    for: $0, multicamGroups: project.multicamGroups, settings: request.settings, quietMaskForMedia: quiet.mask
                )
            }
            if !quiet.unanalyzed.isEmpty {
                edit.notes.append("Couldn't analyze speech in \(quiet.unanalyzed.joined(separator: ", ")); those clips were left as they were.")
            }
            return edit
        } catch let error as ToolError where !quiet.unanalyzed.isEmpty {
            throw ToolError("\(error.message) Couldn't analyze speech in \(quiet.unanalyzed.joined(separator: ", ")).", notice: error.notice)
        }
    }

    func checkCuts(_ project: AgentProjectState, _ args: [String: Any], requestId: Int) throws -> String {
        let request = try CutCheckTools.request(project, args, defaultMinimumPause: SilenceRemovalSettings.default.minimumPauseSeconds)
        let fps = project.timeline.fps
        var loudness: [String: (start: Int, frames: [Float])] = [:]
        for clip in request.clips where clip.durationFrames > 0 {
            loudness[clip.id] = try clipLoudness(clip, fps: fps, requestId: requestId)
        }
        return try CutCheckTools.report(request, fps: fps, loudness: loudness)
    }

    func tightenCuts(_ project: AgentProjectState, _ args: [String: Any], requestId: Int) throws -> TightenCutsOutcome {
        let request = try TightenCutsTools.request(project, args)
        let fps = project.timeline.fps
        var loudness: [String: (start: Int, frames: [Float])] = [:]
        for clip in request.clips where clip.durationFrames > 0 {
            loudness[clip.id] = try clipLoudness(clip, fps: fps, requestId: requestId)
        }
        return try TightenCutsTools.tighten(project, request, loudness: loudness)
    }
}
