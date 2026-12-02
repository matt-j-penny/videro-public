import Foundation

/// swap_clip_media and copy_clip_settings: change what a clip plays or how it looks, keeping its edit.
public enum ClipSourceTools {
    private struct CopySettingsInput: DecodableToolArgs {
        struct TargetTrack: Decodable {
            let trackId: String
            let range: [Int]?
        }

        let sourceClipId: String
        let targetClipIds: [String]?
        let targetTrack: TargetTrack?
        static let allowedKeys: Set<String> = ["sourceClipId", "targetClipIds", "targetTrack"]
    }

    public static func swapClipMedia(_ project: AgentProjectState, _ args: [String: Any]) throws -> AgentEdit {
        try validateUnknownKeys(args, allowed: ["clipId", "mediaRef"], path: "swap_clip_media")
        let clipId = try args.requireString("clipId")
        let mediaRef = try args.requireString("mediaRef")
        guard let replacement = project.mediaInfo(for: mediaRef) else { throw ToolError("Replacement media not found: \(mediaRef)") }
        let plan = try project.timeline.mediaSwapPlan(clipId: clipId, replacement: replacement)
        var next = project.timeline
        if plan.changed {
            next.replaceClipMedia(clipId: plan.clipId, newMediaRef: plan.newMediaRef, trimEndFrames: plan.trimEndFrames)
        }
        return AgentEdit(
            actionName: "Replace Clip Source",
            timeline: next,
            touched: plan.changed ? plan.affectedClipIds : [],
            extra: ["changed": plan.changed, "clipId": plan.clipId, "oldMediaRef": plan.oldMediaRef, "mediaRef": plan.newMediaRef,
                    "affectedClipIds": plan.affectedClipIds]
        )
    }

    public static func copyClipSettings(_ project: AgentProjectState, _ args: [String: Any], measure: TextMeasurer) throws -> AgentEdit {
        if let rawTargetTrack = args["targetTrack"] {
            guard let targetTrack = rawTargetTrack as? [String: Any] else {
                throw ToolError("copy_clip_settings.targetTrack: expected object")
            }
            try validateUnknownKeys(targetTrack, allowed: ["trackId", "range"], path: "copy_clip_settings.targetTrack")
        }
        let input: CopySettingsInput = try decodeToolArgs(args, path: "copy_clip_settings")
        guard (input.targetClipIds != nil) != (input.targetTrack != nil) else {
            throw ToolError("Provide exactly one of 'targetClipIds' or 'targetTrack'")
        }
        let timeline = project.timeline
        guard let source = timeline.clip(id: input.sourceClipId) else { throw ToolError("Clip not found: \(input.sourceClipId)") }

        var targetSelection: [String: Any]?
        var incompatibleClipCount = 0
        var sourceExcluded = false
        let targetClipIds: [String]
        if let explicitIds = input.targetClipIds {
            var seen = Set<String>()
            targetClipIds = explicitIds.filter { seen.insert($0).inserted }
            guard !targetClipIds.isEmpty else { throw ToolError("Provide a non-empty 'targetClipIds' array") }
        } else {
            let targetTrack = input.targetTrack!
            guard let track = timeline.tracks.first(where: { $0.id == targetTrack.trackId }) else {
                throw ToolError("Track not found: \(targetTrack.trackId)")
            }
            let range: Range<Int>?
            if let frames = targetTrack.range {
                guard frames.count == 2, frames[0] >= 0, frames[1] > frames[0] else {
                    throw ToolError("targetTrack.range must be [startFrame, endFrame) with 0 <= startFrame < endFrame")
                }
                range = frames[0]..<frames[1]
            } else {
                range = nil
            }
            let scopedClips = track.clips.filter { clip in
                range.map { clip.startFrame < $0.upperBound && clip.endFrame > $0.lowerBound } ?? true
            }
            targetClipIds = scopedClips.compactMap { $0.id != source.id && $0.mediaType == source.mediaType ? $0.id : nil }
            sourceExcluded = scopedClips.contains { $0.id == source.id }
            incompatibleClipCount = scopedClips.count { $0.id != source.id && $0.mediaType != source.mediaType }
            guard !targetClipIds.isEmpty else {
                throw ToolError("No \(source.mediaType.rawValue) clips matched targetTrack \(targetTrack.trackId)")
            }
            var selection: [String: Any] = ["trackId": targetTrack.trackId]
            if let frames = targetTrack.range { selection["range"] = frames }
            targetSelection = selection
        }

        var next = timeline
        let transfer = try next.applyClipSettings(from: source, to: targetClipIds, measure: measure)

        var extra: [String: Any] = [
            "changed": !transfer.changedClipIds.isEmpty,
            "sourceClipId": source.id,
            "mediaType": source.mediaType.rawValue,
        ]
        if let targetSelection {
            extra["targetTrack"] = targetSelection
            extra["matchedClipCount"] = targetClipIds.count
            extra["changedClipCount"] = transfer.changedClipIds.count
            extra["unchangedClipCount"] = transfer.unchangedClipIds.count
            extra["incompatibleClipCount"] = incompatibleClipCount
            extra["sourceExcluded"] = sourceExcluded
        } else {
            extra["targetClipIds"] = targetClipIds
            extra["changedClipIds"] = transfer.changedClipIds
            extra["unchangedClipIds"] = transfer.unchangedClipIds
        }
        return AgentEdit(
            actionName: "Copy Clip Settings (Agent)",
            timeline: next,
            touched: targetSelection == nil ? transfer.changedClipIds : [],
            extra: extra
        )
    }
}
