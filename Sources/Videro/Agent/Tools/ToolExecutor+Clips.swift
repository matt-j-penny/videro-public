import Foundation

// MARK: - Input shapes (Decodable)

fileprivate struct AddClipsInput: DecodableToolArgs {
    let entries: [Entry]
    static let allowedKeys: Set<String> = ["entries"]

    struct Entry: DecodableToolArgs {
        let mediaRef: String
        let trackIndex: Int?
        let startFrame: Int
        let endFrame: Int?
        let source: [Double]?
        static let allowedKeys: Set<String> = ["mediaRef", "trackIndex", "startFrame", "endFrame", "source"]
    }
}

fileprivate struct InsertClipsInput: DecodableToolArgs {
    let trackIndex: Int
    let atFrame: Int
    let entries: [Entry]
    static let allowedKeys: Set<String> = ["trackIndex", "atFrame", "entries"]

    struct Entry: DecodableToolArgs {
        let mediaRef: String
        let durationFrames: Int?
        let source: [Double]?
        static let allowedKeys: Set<String> = ["mediaRef", "durationFrames", "source"]
    }
}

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

fileprivate struct AddClipSpec {
    let asset: MediaAsset
    var trackId: String?
    let startFrame: Int
    let durationFrames: Int
    let trimStartFrame: Int?
    let trimEndFrame: Int?
}

// MARK: - Handlers

extension ToolExecutor {

    /// Resolves (trimStart, duration, trimEnd) for a clip placement. One length expression per
    /// domain: `source: [startSeconds, endSeconds]` picks a span of the asset (unclamped for
    /// stills — an image is an unbounded still), an exact frame count pins the timeline length.
    fileprivate func resolvePlacement(
        _ asset: MediaAsset, fps: Int,
        durationFrames: Int?, source: [Double]?, path: String, framesLabel: String = "durationFrames"
    ) throws -> (trimStart: Int, duration: Int, trimEnd: Int?) {
        guard durationFrames == nil || source == nil else {
            throw ToolError("\(path): set source OR \(framesLabel), not both — source picks a span of the asset, \(framesLabel) an exact timeline length.")
        }
        let isStill = asset.type == .image
        let sourceLen = secondsToFrame(seconds: asset.duration, fps: fps)

        if let source {
            guard source.count == 2 else {
                throw ToolError("\(path): source must be [startSeconds, endSeconds] (got \(source.count) element\(source.count == 1 ? "" : "s"))")
            }
            guard asset.duration > 0 || isStill else {
                throw ToolError("\(path): source needs a known source length; this asset has none. Use \(framesLabel).")
            }
            let start = max(source[0], 0)
            let end = isStill ? source[1] : min(source[1], asset.duration)
            guard end > start else {
                throw ToolError("\(path): source end (\(source[1])) must be greater than start (\(source[0]))\(isStill ? "" : "; source is \(asset.duration)s").")
            }
            let trimStart = secondsToFrame(seconds: start, fps: fps)
            let duration = max(1, secondsToFrame(seconds: end, fps: fps) - trimStart)
            return (trimStart, duration, nil)
        }
        if let d = durationFrames {
            guard d >= 1 else { throw ToolError("\(path): \(framesLabel) must span at least 1 frame") }
            if !isStill, sourceLen > 0, d > sourceLen {
                throw ToolError("\(path): \(framesLabel) spans \(d) frames but the source is only \(sourceLen).")
            }
            return (0, d, nil)
        }
        guard sourceLen > 0 else {
            throw ToolError("\(path): \(framesLabel) is required for this asset — its source length is unknown.")
        }
        return (0, sourceLen, nil)
    }

    // MARK: add_clips

    func addClips(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        let input: AddClipsInput = try decodeToolArgs(args, path: "add_clips")
        guard !input.entries.isEmpty else { throw ToolError("Missing or empty 'entries' array") }
        // Decodable doesn't reject unknown nested keys; check each raw entry.
        if let raws = args["entries"] as? [Any] {
            for (idx, raw) in raws.enumerated() {
                if let d = raw as? [String: Any] {
                    try validateUnknownKeys(d, allowed: AddClipsInput.Entry.allowedKeys, path: "entries[\(idx)]")
                }
            }
        }

        var prepared: [(entry: AddClipsInput.Entry, asset: MediaAsset, trackId: String?)] = []
        prepared.reserveCapacity(input.entries.count)
        for (idx, entry) in input.entries.enumerated() {
            let asset = try clipSource(entry.mediaRef, editor: editor, path: "entries[\(idx)]")
            var trackId: String? = nil
            if let ti = entry.trackIndex {
                guard editor.timeline.tracks.indices.contains(ti) else {
                    throw ToolError("entries[\(idx)]: track index \(ti) out of range (0..\(editor.timeline.tracks.count - 1))")
                }
                let targetType = editor.timeline.tracks[ti].type
                guard asset.type.isCompatible(with: targetType) else {
                    throw ToolError("entries[\(idx)]: asset type \(asset.type.rawValue) is not compatible with \(targetType.rawValue) track at index \(ti)")
                }
                trackId = editor.timeline.tracks[ti].id
            }
            guard entry.startFrame >= 0 else {
                throw ToolError("entries[\(idx)]: startFrame must be >= 0 (got \(entry.startFrame))")
            }
            prepared.append((entry, asset, trackId))
        }

        // All-or-none for trackIndex: a new track at index 0 would shift any explicit indices.
        let omittedCount = prepared.filter { $0.trackId == nil }.count
        guard omittedCount == 0 || omittedCount == prepared.count else {
            throw ToolError("Mixed trackIndex: \(omittedCount) of \(prepared.count) entries omitted trackIndex. Either set it on every entry or omit it on every entry (to auto-create shared tracks).")
        }

        var specs: [AddClipSpec] = []
        specs.reserveCapacity(prepared.count)
        for (idx, p) in prepared.enumerated() {
            if let end = p.entry.endFrame, end <= p.entry.startFrame {
                throw ToolError("entries[\(idx)]: endFrame (\(end)) must be greater than startFrame (\(p.entry.startFrame))")
            }
            let place = try resolvePlacement(p.asset, fps: editor.timeline.fps,
                                             durationFrames: p.entry.endFrame.map { $0 - p.entry.startFrame },
                                             source: p.entry.source, path: "entries[\(idx)]", framesLabel: "endFrame")
            specs.append(.init(asset: p.asset, trackId: p.trackId, startFrame: p.entry.startFrame,
                               durationFrames: place.duration, trimStartFrame: place.trimStart, trimEndFrame: place.trimEnd))
        }

        let snapshot = timelineSnapshot(editor)
        let actionName = specs.count == 1 ? "Add Clip (Agent)" : "Add Clips (Agent)"
        var settingsNote: String?
        try editor.undo.perform(actionName) {
            settingsNote = applySettingsIfNeededForAgent(
                editor,
                assets: prepared.map(\.asset).filter { $0.type != .sequence }
            )
            if omittedCount == specs.count {
                let needsVideo = specs.contains { $0.asset.type != .audio }
                let needsAudio = specs.contains { $0.asset.type == .audio }
                var videoTrackId: String? = nil
                var audioTrackId: String? = nil
                if needsVideo {
                    videoTrackId = editor.timeline.tracks[editor.insertTrack(at: 0, type: .video)].id
                }
                if needsAudio {
                    audioTrackId = editor.timeline.tracks[
                        editor.insertTrack(at: editor.timeline.tracks.count, type: .audio)
                    ].id
                }
                for i in specs.indices {
                    specs[i].trackId = (specs[i].asset.type == .audio) ? audioTrackId : videoTrackId
                }
            }

            var allAdded: [String] = []
            let nonEmptyBefore = Set(editor.timeline.tracks.filter { !$0.clips.isEmpty }.map(\.id))

            let orderedIndices = specs.indices.sorted {
                let aAudio = specs[$0].asset.type == .audio ? 0 : 1
                let bAudio = specs[$1].asset.type == .audio ? 0 : 1
                if aAudio != bAudio { return aAudio < bAudio }
                return (specs[$0].trackId!, specs[$0].startFrame) < (specs[$1].trackId!, specs[$1].startFrame)
            }
            for i in orderedIndices {
                let spec = specs[i]
                let trackId = spec.trackId!
                guard let trackIdx = editor.timeline.tracks.firstIndex(where: { $0.id == trackId }) else {
                    throw ToolError("entries[\(i)]: destination track no longer exists")
                }
                editor.clearRegion(trackIndex: trackIdx, start: spec.startFrame, end: spec.startFrame + spec.durationFrames, prune: false)
                let ids = editor.placeClip(
                    asset: spec.asset, trackIndex: trackIdx,
                    startFrame: spec.startFrame, durationFrames: spec.durationFrames,
                    trimStartFrame: spec.trimStartFrame, trimEndFrame: spec.trimEndFrame
                )
                guard !ids.isEmpty else {
                    throw ToolError("entries[\(i)]: failed to place clip on track \(trackIdx) at frame \(spec.startFrame)")
                }
                allAdded.append(contentsOf: ids)
            }

            for track in editor.timeline.tracks where track.clips.isEmpty && nonEmptyBefore.contains(track.id) {
                editor.removeTrack(id: track.id)
            }

            let addedIds = allAdded
            editor.registerTimelineUndo(actionName) { vm in
                vm.removeClips(ids: Set(addedIds))
            }
        }
        editor.notifyTimelineChanged()
        return mutationResult(editor, since: snapshot, notes: settingsNote.map { [$0] } ?? [])
    }

    // MARK: insert_clips

    func insertClips(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        let input: InsertClipsInput = try decodeToolArgs(args, path: "insert_clips")
        guard !input.entries.isEmpty else { throw ToolError("Missing or empty 'entries' array") }
        if let raws = args["entries"] as? [Any] {
            for (idx, raw) in raws.enumerated() {
                if let d = raw as? [String: Any] {
                    try validateUnknownKeys(d, allowed: InsertClipsInput.Entry.allowedKeys, path: "entries[\(idx)]")
                }
            }
        }
        guard editor.timeline.tracks.indices.contains(input.trackIndex) else {
            throw ToolError("trackIndex \(input.trackIndex) out of range (0..\(editor.timeline.tracks.count - 1))")
        }
        guard input.atFrame >= 0 else { throw ToolError("atFrame must be >= 0 (got \(input.atFrame))") }
        let targetType = editor.timeline.tracks[input.trackIndex].type

        var resolvedAssets: [MediaAsset] = []
        resolvedAssets.reserveCapacity(input.entries.count)
        for (idx, entry) in input.entries.enumerated() {
            let asset = try clipSource(entry.mediaRef, editor: editor, path: "entries[\(idx)]")
            guard asset.type.isCompatible(with: targetType) else {
                throw ToolError("entries[\(idx)]: asset type \(asset.type.rawValue) is not compatible with \(targetType.rawValue) track at index \(input.trackIndex)")
            }
            resolvedAssets.append(asset)
        }

        var specs: [EditorViewModel.RippleInsertSpec] = []
        specs.reserveCapacity(input.entries.count)
        for (idx, entry) in input.entries.enumerated() {
            let place = try resolvePlacement(resolvedAssets[idx], fps: editor.timeline.fps,
                                             durationFrames: entry.durationFrames,
                                             source: entry.source, path: "entries[\(idx)]")
            specs.append(.init(asset: resolvedAssets[idx], durationFrames: place.duration,
                               trimStartFrame: place.trimStart, trimEndFrame: place.trimEnd))
        }

        let snapshot = timelineSnapshot(editor)
        var settingsNote: String?
        let ids = editor.undo.perform(specs.count == 1 ? "Insert Clip (Agent)" : "Insert Clips (Agent)") {
            settingsNote = applySettingsIfNeededForAgent(
                editor,
                assets: resolvedAssets.filter { $0.type != .sequence }
            )
            return editor.rippleInsertClips(specs: specs, trackIndex: input.trackIndex, atFrame: input.atFrame)
        }
        guard !ids.isEmpty else {
            throw ToolError("Insert failed on track \(input.trackIndex) at frame \(input.atFrame)")
        }
        return mutationResult(editor, since: snapshot, notes: settingsNote.map { [$0] } ?? [])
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
        try validateUnknownKeys(args, allowed: ["reorder", "set", "remove"], path: "manage_tracks")
        let tracks = editor.timeline.tracks

        func trackId(_ index: Int, _ path: String) throws -> String {
            guard tracks.indices.contains(index) else {
                throw ToolError("\(path): track index \(index) out of range (timeline has \(tracks.count) tracks)")
            }
            return tracks[index].id
        }

        func trackId(_ entry: [String: Any], _ path: String) throws -> String {
            if let id = entry["trackId"] as? String {
                guard entry["index"] == nil, tracks.contains(where: { $0.id == id }) else {
                    throw ToolError("\(path): pass one current trackId or index")
                }
                return id
            }
            guard entry["trackId"] == nil, let index = exactJSONInt(entry["index"]) else {
                throw ToolError("\(path): pass one current trackId or index")
            }
            return try trackId(index, path)
        }

        var reorders: [(id: String, to: Int)] = []
        for (i, raw) in (args["reorder"] as? [Any] ?? []).enumerated() {
            guard let entry = raw as? [String: Any] else { throw ToolError("reorder[\(i)] must be an object") }
            let path = "reorder[\(i)]"
            try validateUnknownKeys(entry, allowed: ["trackId", "index", "to"], path: path)
            guard let to = exactJSONInt(entry["to"]) else {
                throw ToolError("\(path): 'to' is required and must be an integer")
            }
            let id = try trackId(entry, path)
            guard let from = tracks.firstIndex(where: { $0.id == id }),
                  tracks.indices.contains(to), tracks[from].type == tracks[to].type else {
                throw ToolError("\(path): destination index \(to) is outside the track's type zone")
            }
            reorders.append((id, to))
        }

        var updates: [(id: String, muted: Bool?, hidden: Bool?, syncLocked: Bool?, name: String?, includesName: Bool)] = []
        for (i, raw) in (args["set"] as? [Any] ?? []).enumerated() {
            guard let entry = raw as? [String: Any] else { throw ToolError("set[\(i)] must be an object") }
            let path = "set[\(i)]"
            try validateUnknownKeys(entry, allowed: ["trackId", "index", "muted", "hidden", "syncLocked", "name"], path: path)
            let muted = entry["muted"] as? Bool
            let hidden = entry["hidden"] as? Bool
            let syncLocked = entry["syncLocked"] as? Bool
            let includesName = entry.keys.contains("name")
            var name: String?
            if includesName {
                guard let rawName = entry["name"] as? String else {
                    throw ToolError("\(path).name must be a string")
                }
                do {
                    name = try TrackName.normalized(rawName)
                } catch {
                    throw ToolError("\(path).name must be one line of at most \(TrackName.maximumLength) characters")
                }
            }
            guard muted != nil || hidden != nil || syncLocked != nil || includesName else {
                throw ToolError("\(path): pass at least one of muted, hidden, syncLocked, name")
            }
            updates.append((try trackId(entry, path), muted, hidden, syncLocked, name, includesName))
        }

        var removeIds: [String] = []
        for (i, raw) in (args["remove"] as? [Any] ?? []).enumerated() {
            let path = "remove[\(i)]"
            if let entry = raw as? [String: Any] {
                try validateUnknownKeys(entry, allowed: ["trackId", "index"], path: path)
                removeIds.append(try trackId(entry, path))
                continue
            }
            guard let index = exactJSONInt(raw) else {
                throw ToolError("\(path) must be an integer index or track selector object")
            }
            removeIds.append(try trackId(index, path))
        }

        guard !reorders.isEmpty || !updates.isEmpty || !removeIds.isEmpty else {
            throw ToolError("Nothing to do — pass at least one of reorder, set, remove.")
        }

        let multicamTrackIds = Set(tracks.filter { t in
            t.clips.contains { $0.multicamGroupId != nil }
        }.map(\.id))
        if removeIds.contains(where: { multicamTrackIds.contains($0) }) {
            throw ToolError("A multicam group's track can't be removed — delete the group's clips first (remove_clips) and the empty track prunes itself.")
        }
        if updates.contains(where: { multicamTrackIds.contains($0.id) && $0.syncLocked == false }) {
            throw ToolError("Sync lock stays on for a multicam group's tracks — unlocking would let ripples shift the group's members apart.")
        }

        let snapshot = timelineSnapshot(editor)
        let removeIdSet = Set(removeIds)
        let removedTracks = tracks.indices.compactMap { i -> [String: Any]? in
            let track = tracks[i]
            guard removeIdSet.contains(track.id) else { return nil }
            return ["trackId": track.id, "index": i, "label": editor.timelineTrackDisplayLabel(at: i), "type": track.type.rawValue]
        }
        var reorderResults: [(trackId: String, from: Int, to: Int)] = []
        var renamedTracks: [[String: Any]] = []
        try editor.undo.perform("Manage Tracks (Agent)") {
            if !reorders.isEmpty {
                let before = editor.timeline
                for r in reorders {
                    guard let from = editor.timeline.tracks.firstIndex(where: { $0.id == r.id }) else { continue }
                    editor.reorderTrackLive(id: r.id, to: r.to)
                    let destination = editor.timeline.tracks.firstIndex(where: { $0.id == r.id }) ?? from
                    reorderResults.append((r.id, from, destination))
                }
                editor.commitTrackReorder(before: before)
            }
            for update in updates {
                guard let idx = editor.timeline.tracks.firstIndex(where: { $0.id == update.id }) else { continue }
                let track = editor.timeline.tracks[idx]
                if let muted = update.muted, track.muted != muted { editor.toggleTrackMute(trackIndex: idx) }
                if let hidden = update.hidden, track.hidden != hidden { editor.toggleTrackHidden(trackIndex: idx) }
                if let syncLocked = update.syncLocked, track.syncLocked != syncLocked {
                    editor.toggleTrackSyncLock(trackIndex: idx)
                }
                if update.includesName {
                    let changed = try editor.setTrackName(id: update.id, to: update.name)
                    renamedTracks.append([
                        "trackId": update.id,
                        "name": editor.timeline.tracks[idx].name ?? NSNull(),
                        "changed": changed,
                    ])
                }
            }
            if !removeIds.isEmpty { editor.removeTracks(ids: removeIds) }
        }

        let order = editor.timeline.tracks.indices.map { i -> [String: Any] in
            let track = editor.timeline.tracks[i]
            var entry: [String: Any] = [
                "trackId": track.id,
                "index": i,
                "label": editor.timelineTrackDisplayLabel(at: i),
                "type": track.type.rawValue,
            ]
            if let name = track.name { entry["name"] = name }
            if track.muted { entry["muted"] = true }
            if track.hidden { entry["hidden"] = true }
            if !track.syncLocked { entry["syncLocked"] = false }
            return entry
        }
        var extra: [String: Any] = ["tracks": order]
        if !reorderResults.isEmpty {
            extra["reordered"] = reorderResults.map { ["trackId": $0.trackId, "from": $0.from, "to": $0.to, "changed": $0.from != $0.to] }
        }
        if !renamedTracks.isEmpty { extra["renamed"] = renamedTracks }
        if !removedTracks.isEmpty { extra["removedTracks"] = removedTracks }
        return mutationResult(editor, since: snapshot, extra: extra)
    }
}
