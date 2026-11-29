import Foundation

// MARK: - Input shapes (Decodable)

fileprivate struct ManageClipLinksInput: DecodableToolArgs {
    enum Action: String, Decodable {
        case link
        case unlink
    }

    let action: Action
    let clipIds: [String]
    static let allowedKeys: Set<String> = ["action", "clipIds"]
}

fileprivate struct CopyClipSettingsInput: DecodableToolArgs {
    struct TargetTrack: Decodable {
        let trackId: String
        let range: [Int]?
    }

    let sourceClipId: String
    let targetClipIds: [String]?
    let targetTrack: TargetTrack?
    static let allowedKeys: Set<String> = ["sourceClipId", "targetClipIds", "targetTrack"]
}

// MARK: - Handlers

extension ToolExecutor {

    // MARK: add_clips

    func addClips(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        place(try PlacementTools.addClips(editor.agentProjectState, args), on: editor)
    }

    // MARK: insert_clips

    func insertClips(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        do {
            return place(try PlacementTools.insertClips(editor.agentProjectState, args), on: editor)
        } catch let error as ToolError {
            if let notice = error.notice { editor.refuseRipple(reason: notice) }
            throw error
        }
    }

    /// Commits a placement, then starts thumbnails and waveforms for the media it placed.
    private func place(_ edit: AgentEdit, on editor: EditorViewModel) -> ToolResult {
        let existing = Set(editor.timeline.tracks.flatMap { $0.clips.map(\.id) })
        let placedRefs = Set(edit.timeline.tracks.flatMap { $0.clips.filter { !existing.contains($0.id) }.map(\.mediaRef) })
        let result = apply(edit, to: editor)
        for asset in editor.mediaAssets where placedRefs.contains(asset.id) {
            editor.prepareMediaVisuals(for: asset)
        }
        return result
    }

    // MARK: remove_clips

    func removeClips(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        apply(try ClipTools.removeClips(editor.agentProjectState, args), to: editor)
    }

    // MARK: manage_clip_links

    func manageClipLinks(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        let input: ManageClipLinksInput = try decodeToolArgs(args, path: "manage_clip_links")
        guard !input.clipIds.isEmpty else {
            throw ToolError("manage_clip_links.clipIds must be a non-empty array")
        }
        for (index, id) in input.clipIds.enumerated() {
            guard !id.isEmpty else {
                throw ToolError("manage_clip_links.clipIds[\(index)] must be a non-empty clip ID")
            }
            guard editor.findClip(id: id) != nil else { throw ToolError("Clip not found: \(id)") }
        }

        let clipIds = Set(input.clipIds)
        let targets: Set<String>
        switch input.action {
        case .link:
            guard let resolved = editor.linkTargets(for: clipIds) else {
                throw ToolError("Link requires at least two clips of different media types that are not already one link group")
            }
            targets = resolved
        case .unlink:
            targets = editor.unlinkTargets(for: clipIds)
            guard !targets.isEmpty else { throw ToolError("None of the provided clips is linked") }
        }

        let snapshot = timelineSnapshot(editor)
        switch input.action {
        case .link:
            editor.linkClips(ids: targets)
        case .unlink:
            editor.unlinkClips(ids: targets)
        }
        return mutationResult(editor, since: snapshot, touched: Array(targets))
    }

    // MARK: move_clips

    func moveClips(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        apply(try ClipTools.moveClips(editor.agentProjectState, args), to: editor)
    }

    // MARK: swap_clip_media

    func swapClipMedia(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        try validateUnknownKeys(args, allowed: ["clipId", "mediaRef"], path: "swap_clip_media")
        let clipId = try args.requireString("clipId")
        let replacement = try asset(args.requireString("mediaRef"), editor: editor, label: "Replacement media")
        let snapshot = timelineSnapshot(editor)
        let plan = try editor.swapClipMedia(clipId: clipId, replacement: replacement)

        return mutationResult(
            editor,
            since: snapshot,
            touched: plan.changed ? plan.affectedClipIds : [],
            extra: ["changed": plan.changed, "clipId": plan.clipId,
                    "oldMediaRef": plan.oldMediaRef, "mediaRef": plan.newMediaRef,
                    "affectedClipIds": plan.affectedClipIds]
        )
    }

    // MARK: set_clip_properties

    func setClipProperties(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        apply(try ClipPropertyTools.setClipProperties(editor.agentProjectState, args), to: editor)
    }

    // MARK: set_keyframes

    func setKeyframes(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        apply(try ClipPropertyTools.setKeyframes(editor.agentProjectState, args), to: editor)
    }

    // MARK: copy_clip_settings

    func copyClipSettings(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        if let rawTargetTrack = args["targetTrack"] {
            guard let targetTrack = rawTargetTrack as? [String: Any] else {
                throw ToolError("copy_clip_settings.targetTrack: expected object")
            }
            try validateUnknownKeys(
                targetTrack,
                allowed: ["trackId", "range"],
                path: "copy_clip_settings.targetTrack"
            )
        }
        let input: CopyClipSettingsInput = try decodeToolArgs(args, path: "copy_clip_settings")
        guard (input.targetClipIds != nil) != (input.targetTrack != nil) else {
            throw ToolError("Provide exactly one of 'targetClipIds' or 'targetTrack'")
        }

        let settings = try editor.clipSettingsSnapshot(for: input.sourceClipId)

        var targetSelection: [String: Any]?
        var incompatibleClipCount = 0
        var sourceExcluded = false
        let targetClipIds: [String]
        if let explicitIds = input.targetClipIds {
            var seen = Set<String>()
            targetClipIds = explicitIds.filter { seen.insert($0).inserted }
            guard !targetClipIds.isEmpty else {
                throw ToolError("Provide a non-empty 'targetClipIds' array")
            }
        } else {
            guard let targetTrack = input.targetTrack else {
                throw ToolError("Provide exactly one of 'targetClipIds' or 'targetTrack'")
            }
            guard let track = editor.timeline.tracks.first(where: { $0.id == targetTrack.trackId }) else {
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
            targetClipIds = scopedClips.compactMap {
                $0.id != input.sourceClipId && $0.mediaType == settings.mediaType ? $0.id : nil
            }
            sourceExcluded = scopedClips.contains { $0.id == input.sourceClipId }
            incompatibleClipCount = scopedClips.count {
                $0.id != input.sourceClipId && $0.mediaType != settings.mediaType
            }
            guard !targetClipIds.isEmpty else {
                throw ToolError("No \(settings.mediaType.rawValue) clips matched targetTrack \(targetTrack.trackId)")
            }
            var selection: [String: Any] = ["trackId": targetTrack.trackId]
            if let frames = targetTrack.range { selection["range"] = frames }
            targetSelection = selection
        }

        let snapshot = timelineSnapshot(editor)
        let transfer = try editor.applyClipSettings(
            settings,
            to: targetClipIds,
            actionName: "Copy Clip Settings (Agent)"
        )

        var extra: [String: Any] = [
            "changed": !transfer.changedClipIds.isEmpty,
            "sourceClipId": input.sourceClipId,
            "mediaType": settings.mediaType.rawValue,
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
        return mutationResult(
            editor,
            since: snapshot,
            touched: targetSelection == nil ? transfer.changedClipIds : [],
            extra: extra
        )
    }

    // MARK: split_clips

    func splitClips(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        apply(try ClipTools.splitClips(editor.agentProjectState, args), to: editor)
    }

    // MARK: ripple_delete_ranges

    func rippleDeleteRanges(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        apply(try ClipTools.rippleDeleteRanges(editor.agentProjectState, args), to: editor)
    }

    // MARK: manage_tracks

    func manageTracks(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        apply(try TrackTools.manageTracks(editor.agentProjectState, args), to: editor)
    }
}
