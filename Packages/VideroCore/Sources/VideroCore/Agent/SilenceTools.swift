import Foundation

/// A parsed remove_silence request, validated before any audio is analyzed.
public struct RemoveSilenceRequest: Sendable {
    public let settings: SilenceRemovalSettings
    /// Nil processes the whole timeline.
    public let clipIds: [String]?
}

/// remove_silence: ripple-deletes dead air found by speech detection.
public enum SilenceTools {
    private static let removeSilenceAllowedKeys: Set<String> = ["clipIds", "minimumPauseSeconds", "speechPaddingSeconds"]

    /// `defaults` are the editor's Minimum Pause and Speech Padding controls.
    public static func removeSilenceRequest(
        _ project: AgentProjectState,
        _ args: [String: Any],
        defaults: SilenceRemovalSettings
    ) throws -> RemoveSilenceRequest {
        let settings = try settings(args, defaults: defaults)
        guard let rawClipIds = args["clipIds"] else {
            return RemoveSilenceRequest(settings: settings, clipIds: nil)
        }
        guard let values = rawClipIds as? [Any], !values.isEmpty else {
            throw ToolError("remove_silence: clipIds must be a non-empty array of clip IDs.")
        }
        var seen = Set<String>()
        let clipIds = try values.enumerated().compactMap { index, raw -> String? in
            guard let value = raw as? String,
                  !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ToolError("remove_silence: clipIds[\(index)] must be a non-empty string.")
            }
            guard project.timeline.location(ofClip: value) != nil else {
                throw ToolError("Clip not found: \(value)")
            }
            return seen.insert(value).inserted ? value : nil
        }
        return RemoveSilenceRequest(settings: settings, clipIds: clipIds)
    }

    public static func settings(_ args: [String: Any], defaults: SilenceRemovalSettings) throws -> SilenceRemovalSettings {
        try validateUnknownKeys(args, allowed: removeSilenceAllowedKeys, path: "remove_silence")

        func value(_ key: String, fallback: Double, range: ClosedRange<Double>) throws -> Double {
            guard args[key] != nil else { return fallback }
            guard let value = args.double(key), value.isFinite, range.contains(value) else {
                throw ToolError(
                    "remove_silence: \(key) must be a finite number from "
                    + "\(range.lowerBound) through \(range.upperBound)."
                )
            }
            return value
        }

        let minimumPause = try value(
            "minimumPauseSeconds",
            fallback: defaults.minimumPauseSeconds,
            range: SilenceRemovalSettings.minimumPauseRange
        )
        let speechPadding = try value(
            "speechPaddingSeconds",
            fallback: defaults.speechPaddingSeconds,
            range: SilenceRemovalSettings.speechPaddingRange
        )
        guard let settings = SilenceRemovalSettings(
            minimumPauseSeconds: minimumPause,
            speechPaddingSeconds: speechPadding
        ) else {
            throw ToolError("remove_silence: invalid silence-removal settings.")
        }
        return settings
    }

    /// Ripples the request's dead air as one action. `removableMask` gives a clip's removable VAD cells, or nil while unknown.
    public static func removeSilence(
        _ project: AgentProjectState,
        _ request: RemoveSilenceRequest,
        removableMask: (Clip) throws -> [Bool]?
    ) throws -> AgentEdit {
        let result: DeadAirRemoval.Result?
        do {
            if let clipIds = request.clipIds {
                result = try DeadAirRemoval.remove(
                    clipIds: clipIds, from: project.timeline, settings: request.settings,
                    ripplingMarkers: project.ripplesMarkers, multicamGroups: project.multicamGroups,
                    removableMask: removableMask
                )
            } else {
                result = try DeadAirRemoval.removeAll(
                    from: project.timeline, settings: request.settings,
                    ripplingMarkers: project.ripplesMarkers, multicamGroups: project.multicamGroups,
                    removableMask: removableMask
                )
            }
        } catch let error as DeadAirSelectionError {
            throw ToolError("remove_silence: \(error.message)")
        }
        guard let result else {
            let scope = request.clipIds == nil ? "on the timeline" : "in the selected clips"
            throw ToolError("No dead air \(scope). Speech analysis may still be running, or the audio has no quiet non-speech sections.")
        }
        if let refusal = result.refusal, result.sections == 0 {
            throw ToolError("Ripple delete refused: \(refusal)", notice: refusal)
        }
        var notes: [String] = []
        if let refusal = result.refusal {
            notes.append("A later track refused: \(refusal). Earlier tracks were already edited.")
        }
        var extra: [String: Any] = [
            "sectionsRemoved": result.sections,
            "removedFrames": result.removedFrames,
            "minimumPauseSeconds": request.settings.minimumPauseSeconds,
            "speechPaddingSeconds": request.settings.speechPaddingSeconds,
        ]
        if let clipIds = request.clipIds { extra["clipIds"] = clipIds }
        return AgentEdit(actionName: "Remove Silence (Agent)", timeline: result.timeline, extra: extra, notes: notes)
    }
}
