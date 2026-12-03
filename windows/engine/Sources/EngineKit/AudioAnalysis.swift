import Foundation
import VideroCore

/// `{"callback":"speechActivity","id":…,"path":…}`: Silero speech spans over the whole file in source seconds,
/// its 32 ms cell count, and its waveform peaks normalized like the Mac's (0 = full scale, 1 = -50 dB or quieter).
/// With `cachedOnly` the host answers `{"error":"pending"}` instead of analyzing a file it hasn't yet.
struct SpeechActivityCallback: Encodable, Equatable {
    var callback = "speechActivity"
    var id: Int
    var path: String
    var cachedOnly: Bool?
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
    /// A cachedOnly request for a file the host hasn't analyzed yet.
    case pending
}

extension HostLink {
    static let speechModelMissingMessage = "Silence detection needs Videro's on-device speech model, which isn't downloaded. Ask the user to download it from the Agent panel, then try again."

    func speechActivity(path: String, requestId: Int, cachedOnly: Bool = false) throws -> (analysis: SpeechActivity.Analysis, waveform: [Float]) {
        let reply: SpeechActivityReply = try call(SpeechActivityCallback(id: requestId, path: path, cachedOnly: cachedOnly ? true : nil))
        if reply.error == "model_not_installed" { throw HostAudioFailure.speechModelMissing }
        if reply.error == "pending" { throw HostAudioFailure.pending }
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

/// Each analyzed file's quiet non-speech cells for the session, keyed by its path, size and modification date
/// so a changed file is analyzed again. Nil records a file with no audio to analyze.
final class QuietMaskCache {
    struct Key: Hashable {
        let path: String
        let size: Int64
        let modified: Double

        init?(_ url: URL) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
            path = url.path
            size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
            modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        }
    }

    private static let capacity = 512
    private var masks: [Key: [Bool]?] = [:]
    private var insertionOrder: [Key] = []

    subscript(key: Key) -> [Bool]?? { masks[key] }

    func store(_ mask: [Bool]?, for key: Key) {
        if masks[key] == nil, masks.count >= Self.capacity, let evicted = insertionOrder.first {
            masks.removeValue(forKey: evicted)
            insertionOrder.removeFirst()
        }
        if masks.updateValue(mask, forKey: key) == nil { insertionOrder.append(key) }
    }
}

/// Quiet non-speech cells per media file for one request, from the session cache or the host.
/// `cachedOnly` leaves files the host hasn't analyzed unknown and lists them in `pendingPaths` instead of waiting.
final class QuietSpeechMasks {
    private let host: HostLink
    private let requestId: Int
    private let cache: QuietMaskCache
    private let cachedOnly: Bool
    private let mediaPath: (String) -> URL?
    private var masks: [String: [Bool]?] = [:]
    /// Files the host couldn't analyze, as "name (reason)".
    private(set) var unanalyzed: [String] = []
    private(set) var pendingPaths: [String] = []

    init(host: HostLink, requestId: Int, cache: QuietMaskCache, cachedOnly: Bool, mediaPath: @escaping (String) -> URL?) {
        self.host = host
        self.requestId = requestId
        self.cache = cache
        self.cachedOnly = cachedOnly
        self.mediaPath = mediaPath
    }

    func mask(for mediaRef: String) throws -> [Bool]? {
        if let known = masks[mediaRef] { return known }
        var mask: [Bool]?
        if let url = mediaPath(mediaRef), let key = QuietMaskCache.Key(url) {
            if let cached = cache[key] {
                mask = cached
            } else {
                do {
                    let result = try host.speechActivity(path: url.path, requestId: requestId, cachedOnly: cachedOnly)
                    mask = SpeechActivity.quietNonSpeechMask(speech: result.analysis.mask, waveform: result.waveform)
                    cache.store(mask, for: key)
                } catch HostAudioFailure.speechModelMissing {
                    throw ToolError(HostLink.speechModelMissingMessage)
                } catch HostAudioFailure.unreadable(let reason) {
                    unanalyzed.append("\(url.lastPathComponent) (\(reason))")
                } catch HostAudioFailure.pending {
                    pendingPaths.append(url.path)
                }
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

    func quietSpeechMasks(requestId: Int, cachedOnly: Bool) -> QuietSpeechMasks {
        QuietSpeechMasks(host: host, requestId: requestId, cache: quietMasks, cachedOnly: cachedOnly, mediaPath: onlineMediaURL)
    }

    /// remove_silence, and with `cachedOnly` the Audio tab's Remove, which ripples only the dead air it already shows.
    func removeSilence(_ project: AgentProjectState, _ args: [String: Any], requestId: Int, cachedOnly: Bool = false) throws -> AgentEdit {
        let request = try SilenceTools.removeSilenceRequest(project, args, defaults: silenceRemovalSettings)
        let quiet = quietSpeechMasks(requestId: requestId, cachedOnly: cachedOnly)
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
        let request = try CutCheckTools.request(project, args, defaultMinimumPause: silenceRemovalSettings.minimumPauseSeconds)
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
