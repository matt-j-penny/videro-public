import Foundation

/// A source swap: the anchor clip, its old and new media, the linked clips that follow, and their new tail trims.
public struct ClipMediaSwapPlan: Equatable, Sendable {
    public let clipId: String
    public let oldMediaRef: String
    public let newMediaRef: String
    public let affectedClipIds: [String]
    public let trimEndFrames: [String: Int]
    public var changed: Bool { oldMediaRef != newMediaRef }
}

extension Timeline {
    /// `anchor` plus the linked clips that play the same media.
    public func linkedClipIdsSharingMedia(anchor: String) -> Set<String> {
        guard let clip = clip(id: anchor) else { return [anchor] }
        var ids: Set<String> = [anchor]
        if let groupId = clip.linkGroupId {
            for track in tracks {
                for c in track.clips where c.linkGroupId == groupId && c.mediaRef == clip.mediaRef { ids.insert(c.id) }
            }
        }
        return ids
    }

    /// The clips a swap of `clipId` changes, sorted; throws when the clip can't take another source.
    public func mediaSwapTargetClipIds(for clipId: String) throws -> [String] {
        guard let clip = clip(id: clipId) else { throw ToolError("Clip not found: \(clipId)") }
        guard !clip.mediaType.isGenerated, !clip.sourceClipType.isGenerated, clip.sourceClipType != .sequence else {
            throw ToolError("This clip does not support media source swapping.")
        }
        let ids = linkedClipIdsSharingMedia(anchor: clipId).sorted()
        guard !ids.contains(where: { self.clip(id: $0)?.multicamGroupId != nil }) else { throw ToolError("Use change_cam for multicam clips.") }
        return ids
    }

    /// Plans replacing `clipId`'s source (and its linked clips') with `replacement`, keeping each clip's in point and length.
    public func mediaSwapPlan(clipId: String, replacement: MediaInfo, targetClipIds: [String]? = nil) throws -> ClipMediaSwapPlan {
        guard let anchor = clip(id: clipId) else { throw ToolError("Clip not found: \(clipId)") }
        let ids = try targetClipIds ?? mediaSwapTargetClipIds(for: clipId)
        let targets = ids.compactMap(clip(id:))
        guard targets.count == ids.count else { throw ToolError("Linked clip not found.") }
        guard targets.allSatisfy({ $0.sourceClipType == replacement.type }) else { throw ToolError("Replacement must match the clip's source type.") }
        guard anchor.mediaRef != replacement.id else {
            return ClipMediaSwapPlan(clipId: clipId, oldMediaRef: anchor.mediaRef, newMediaRef: replacement.id, affectedClipIds: ids, trimEndFrames: [:])
        }
        if replacement.type == .video, !replacement.hasAudio, targets.contains(where: { $0.mediaType == .audio }) {
            throw ToolError("Replacement video has no audio for the linked clip.")
        }

        var trimEndFrames: [String: Int] = [:]
        if replacement.type != .image {
            let duration = replacement.durationSeconds.isFinite && replacement.durationSeconds > 0 ? replacement.durationSeconds : 0
            let rawAvailable = (duration * Double(fps)).rounded(.down)
            guard let available = Int(exactly: rawAvailable), available > 0 else {
                throw ToolError("Replacement media has no valid duration.")
            }
            for clip in targets {
                let rawConsumed = (Double(clip.durationFrames) * clip.speed).rounded()
                guard let consumed = Int(exactly: rawConsumed), consumed >= 0 else {
                    throw ToolError("Clip has invalid source timing.")
                }
                let (required, overflow) = clip.trimStartFrame.addingReportingOverflow(consumed)
                guard !overflow, required >= 0, required <= available else {
                    throw ToolError("Replacement media is too short for the clip's source range.")
                }
                trimEndFrames[clip.id] = available - required
            }
        }
        return ClipMediaSwapPlan(clipId: clipId, oldMediaRef: anchor.mediaRef, newMediaRef: replacement.id,
                                 affectedClipIds: ids, trimEndFrames: trimEndFrames)
    }

    /// Points `clipId` and its linked clips sharing its media at `newMediaRef`; `trimEndFrames` sets their tail trims,
    /// or `resetTrim` clears both trims.
    public mutating func replaceClipMedia(clipId: String, newMediaRef: String, resetTrim: Bool = false, trimEndFrames: [String: Int] = [:]) {
        guard let clip = clip(id: clipId), clip.mediaRef != newMediaRef else { return }
        for id in linkedClipIdsSharingMedia(anchor: clipId) {
            modifyClip(id: id) {
                $0.mediaRef = newMediaRef
                if resetTrim {
                    $0.trimStartFrame = 0
                    $0.trimEndFrame = 0
                } else if let trimEndFrame = trimEndFrames[$0.id] {
                    $0.trimEndFrame = trimEndFrame
                }
            }
        }
    }
}
