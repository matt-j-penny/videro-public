import Foundation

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
    func place(_ edit: AgentEdit, on editor: EditorViewModel) -> ToolResult {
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
        let edit = try LinkTools.manageClipLinks(editor.agentProjectState, args)
        let result = apply(edit, to: editor)
        if edit.actionName == "Unlink" { editor.selectedClipIds.removeAll() }
        return result
    }

    // MARK: move_clips

    func moveClips(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        apply(try ClipTools.moveClips(editor.agentProjectState, args), to: editor)
    }

    // MARK: swap_clip_media

    func swapClipMedia(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        let edit = try ClipSourceTools.swapClipMedia(editor.agentProjectState, args)
        let result = apply(edit, to: editor)
        if let mediaRef = edit.extra["mediaRef"] as? String, let asset = editor.mediaAssets.first(where: { $0.id == mediaRef }) {
            editor.prepareMediaVisuals(for: asset)
        }
        return result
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
        apply(try ClipSourceTools.copyClipSettings(editor.agentProjectState, args, measure: TextLayout.measure), to: editor)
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
