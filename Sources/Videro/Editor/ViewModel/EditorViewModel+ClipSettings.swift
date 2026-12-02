import Foundation

struct ClipSettingsSnapshot: Sendable {
    let sourceClipId: String
    fileprivate let clip: Clip

    var mediaType: ClipType { clip.mediaType }
}

extension EditorViewModel {
    func copiedClipSettings(for mediaType: ClipType) -> ClipSettingsSnapshot? {
        let sources = clipClipboard.map(\.clip).filter { $0.mediaType == mediaType }
        guard sources.count == 1, let source = sources.first else { return nil }
        return ClipSettingsSnapshot(sourceClipId: source.id, clip: source)
    }

    func pasteClipSettingsFromClipboard(to clipIds: [String]) {
        guard let mediaType = clipIds.compactMap({ clipFor(id: $0)?.mediaType }).first,
              let settings = copiedClipSettings(for: mediaType) else {
            mediaPanelToast = MediaPanelToast(message: L10n.string("Copy one clip of the same type and try again."))
            return
        }
        do {
            _ = try applyClipSettings(settings, to: clipIds)
        } catch {
            mediaPanelToast = MediaPanelToast(message: L10n.string("Select compatible clips and paste settings again."))
            Log.editor.notice("paste clip settings failed: \(error)")
        }
    }

    func clipSettingsSnapshot(for clipId: String) throws -> ClipSettingsSnapshot {
        guard let clip = clipFor(id: clipId) else {
            throw ToolError("Clip not found: \(clipId)")
        }
        return ClipSettingsSnapshot(sourceClipId: clipId, clip: clip)
    }

    func compatibleClipSettingsTargets(in clipIds: [String], for snapshot: ClipSettingsSnapshot) -> [String] {
        clipIds.filter {
            $0 != snapshot.sourceClipId && clipFor(id: $0)?.mediaType == snapshot.mediaType
        }
    }

    @discardableResult
    func applyClipSettings(
        _ snapshot: ClipSettingsSnapshot,
        to targetClipIds: [String],
        actionName: String = L10n.string("Paste Clip Settings")
    ) throws -> ClipSettingsTransferResult {
        var next = timeline
        let transfer = try next.applyClipSettings(from: snapshot.clip, to: targetClipIds, measure: TextLayout.measure)
        let replacements = Dictionary(uniqueKeysWithValues: transfer.changedClipIds.compactMap { id in next.clip(id: id).map { (id, $0) } })
        commitClipProperties(clipIds: transfer.changedClipIds, actionName: actionName) { clip in
            if let replacement = replacements[clip.id] { clip = replacement }
        }
        return transfer
    }
}
