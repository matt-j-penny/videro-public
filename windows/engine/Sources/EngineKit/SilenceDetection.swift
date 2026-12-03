import Foundation
import VideroCore

/// Arguments of the Audio tab's Silence Detection commands.
struct SilenceRequest: Decodable {
    var timelineId: String?
    /// silenceDetection: new Minimum Pause and Speech Padding; a missing one keeps its value.
    var minimumPauseSeconds: Double?
    var speechPaddingSeconds: Double?
}

/// A class so the reply adds one pointer to every EngineResponse, whose debug-build stack frames are already deep.
public final class SilenceReply: Encodable, Sendable {
    public struct ClipDeadAir: Encodable, Sendable {
        public var clipId: String
        /// The clip's span when measured, so a stale reply isn't drawn over a moved or trimmed clip.
        public var startFrame: Int
        public var durationFrames: Int
        /// Timeline frames as [start, end).
        public var ranges: [[Int]]
    }

    public let minimumPauseSeconds: Double
    public let speechPaddingSeconds: Double
    public let defaultMinimumPauseSeconds = SilenceRemovalSettings.default.minimumPauseSeconds
    public let defaultSpeechPaddingSeconds = SilenceRemovalSettings.default.speechPaddingSeconds
    public let minimumPauseRange = [SilenceRemovalSettings.minimumPauseRange.lowerBound, SilenceRemovalSettings.minimumPauseRange.upperBound]
    public let speechPaddingRange = [SilenceRemovalSettings.speechPaddingRange.lowerBound, SilenceRemovalSettings.speechPaddingRange.upperBound]
    /// The sections Remove ripples, merged per track as the Mac counts them.
    public let sectionCount: Int
    public let clips: [ClipDeadAir]
    /// Files whose speech the host hasn't analyzed yet, for the app to analyze in the background and ask again.
    public let pendingPaths: [String]

    init(settings: SilenceRemovalSettings, sectionCount: Int, clips: [ClipDeadAir], pendingPaths: [String]) {
        minimumPauseSeconds = settings.minimumPauseSeconds
        speechPaddingSeconds = settings.speechPaddingSeconds
        self.sectionCount = sectionCount
        self.clips = clips
        self.pendingPaths = pendingPaths
    }
}

extension Engine {
    static let silenceCommands: Set<String> = ["silenceDetection", "removeDeadAir"]

    /// The Audio tab's commands. Both read only speech the host has already analyzed, so neither waits on analysis.
    mutating func silenceCommand(line: String, command: String, requestId: Int) throws -> EngineResponse {
        let r = try JSONDecoder().decode(SilenceRequest.self, from: Data(line.utf8))
        guard let timelineId = r.timelineId else {
            throw EngineError(code: "invalid_request", message: "\(command) requires timelineId")
        }
        let project = projectState(try timeline(timelineId), frame: 0)
        if command == "removeDeadAir" {
            var edit: AgentEdit
            do {
                edit = try removeSilence(project, [:], requestId: requestId, cachedOnly: true)
            } catch let error as ToolError {
                throw EngineError(code: "refused", message: error.notice ?? error.message)
            }
            edit.actionName = "Remove Dead Air"
            var response = try commit(edit, project: project, requestId: requestId)
            if !edit.notes.isEmpty { response.message = edit.notes.joined(separator: " ") }
            return response
        }
        if r.minimumPauseSeconds != nil || r.speechPaddingSeconds != nil {
            guard let settings = SilenceRemovalSettings(
                minimumPauseSeconds: r.minimumPauseSeconds ?? silenceRemovalSettings.minimumPauseSeconds,
                speechPaddingSeconds: r.speechPaddingSeconds ?? silenceRemovalSettings.speechPaddingSeconds
            ) else {
                throw EngineError(code: "invalid_value", message: "Minimum Pause must be 0.25–3 s and Speech Padding 0–0.5 s")
            }
            silenceRemovalSettings = settings
        }
        var response = EngineResponse(id: requestId, ok: true)
        response.silence = try deadAir(project, requestId: requestId)
        return response
    }

    /// The dead air the Audio tab marks and counts, from speech the host has analyzed so far.
    private func deadAir(_ project: AgentProjectState, requestId: Int) throws -> SilenceReply {
        let settings = silenceRemovalSettings, timeline = project.timeline
        let quiet = quietSpeechMasks(requestId: requestId, cachedOnly: true)
        var removable: [String: [Bool]?] = [:]
        let mask = { (clip: Clip) throws -> [Bool]? in
            if let known = removable[clip.id] { return known }
            let value = try DeadAirMaskResolver.removableMask(
                for: clip, multicamGroups: project.multicamGroups, settings: settings, quietMaskForMedia: quiet.mask
            )
            removable[clip.id] = value
            return value
        }
        let sectionCount = try DeadAirRemoval.allDeadAir(in: timeline, settings: settings, removableMask: mask)
            .reduce(0) { $0 + $1.ranges.count }
        var clips: [SilenceReply.ClipDeadAir] = []
        for track in timeline.tracks where track.type == .audio {
            for clip in track.clips {
                let ranges = try DeadAirRemoval.ranges(for: clip, fps: timeline.fps, settings: settings, removableMask: mask)
                guard !ranges.isEmpty else { continue }
                clips.append(.init(clipId: clip.id, startFrame: clip.startFrame, durationFrames: clip.durationFrames,
                                   ranges: ranges.map { [$0.start, $0.end] }))
            }
        }
        return SilenceReply(settings: settings, sectionCount: sectionCount, clips: clips,
                            pendingPaths: Array(Set(quiet.pendingPaths)).sorted())
    }
}
