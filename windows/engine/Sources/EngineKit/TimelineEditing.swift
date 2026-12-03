import Foundation
import VideroCore

/// Arguments of the hands-on timeline editing commands. Each command is one undo step made with VideroCore's rules.
struct TimelineEditRequest: Decodable {
    var timelineId: String?
    var clipIds: [String]?
    var clipId: String?
    var rightClipId: String?
    var leadClipId: String?
    var edge: String?
    var deltaFrames: Int?
    var trackDelta: Int?
    var linked: Bool?
    var preview: Bool?
    var snap: SnapRequest?
    var frame: Int?
    var trackIndex: Int?
    /// move: drop onto a new track inserted before this index.
    var newTrackAt: Int?
    /// move: leave the originals and place copies (Alt-drag).
    var duplicate: Bool?
    var trackId: String?
    var trackIds: [String]?
    var type: String?
    var name: String?
    var flag: String?
    var height: Double?
    var toIndex: Int?
    var targetId: String?
    var startFrame: Int?
    var endFrame: Int?
    var ripple: Bool?
    var speed: Double?
    var clipboard: String?
    var allTracks: Bool?
}

extension Engine {
    /// Handles a timeline editing command, or returns nil when `request.command` isn't one.
    mutating func timelineEditCommand(line: String, request: EngineRequest) throws -> EngineResponse? {
        let r = try JSONDecoder().decode(TimelineEditRequest.self, from: Data(line.utf8))
        let id = request.id
        func need<T>(_ value: T?, _ what: String) throws -> T {
            guard let value else { throw EngineError(code: "invalid_request", message: "\(request.command) requires \(what)") }
            return value
        }
        switch request.command {
        // Tracks
        case "addTrack":
            let type: ClipType = r.type == "audio" ? .audio : .video
            let timelineId = try need(r.timelineId, "timelineId")
            return try edit(timelineId: timelineId, actionName: "Add Track", requestId: id) {
                $0.insertTrack(Track(type: type), at: r.trackIndex ?? (type == .audio ? $0.tracks.count : 0))
            }
        case "removeTracks":
            let ids = Set(try need(r.trackIds, "trackIds"))
            return try edit(timelineId: try need(r.timelineId, "timelineId"), actionName: ids.count == 1 ? "Remove Track" : "Remove Tracks", requestId: id) {
                $0.removeTracks(ids: ids)
            }
        case "renameTrack":
            let name: String?
            do { name = try TrackName.normalized(r.name) } catch {
                throw EngineError(code: "invalid_name", message: "Track names are up to \(TrackName.maximumLength) characters on one line")
            }
            let trackId = try need(r.trackId, "trackId")
            return try edit(timelineId: try need(r.timelineId, "timelineId"), actionName: "Rename Track", requestId: id) { t in
                guard let i = t.tracks.firstIndex(where: { $0.id == trackId }) else { return }
                t.tracks[i].name = name
            }
        case "reorderTrack":
            let trackId = try need(r.trackId, "trackId"), to = try need(r.toIndex, "toIndex")
            return try edit(timelineId: try need(r.timelineId, "timelineId"), actionName: "Reorder Track", requestId: id, preview: r.preview ?? false) {
                $0.reorderTrack(id: trackId, toward: to)
            }
        case "setTrackFlag":
            return try setTrackFlag(timelineId: try need(r.timelineId, "timelineId"), trackId: try need(r.trackId, "trackId"),
                                    flag: try need(r.flag, "flag"), requestId: id)
        case "setTrackHeight":
            let trackId = try need(r.trackId, "trackId"), height = try need(r.height, "height")
            return try edit(timelineId: try need(r.timelineId, "timelineId"), actionName: "Resize Track", requestId: id, preview: r.preview ?? false) { t in
                guard let i = t.tracks.firstIndex(where: { $0.id == trackId }) else { return }
                t.tracks[i].displayHeight = max(TrackSize.minHeight, min(TrackSize.maxHeight, CGFloat(height)))
            }

        // Timelines
        case "newTimeline", "duplicateTimeline":
            return try addTimeline(duplicating: request.command == "duplicateTimeline" ? try need(r.targetId, "targetId") : nil,
                                   from: try need(r.timelineId, "timelineId"), requestId: id)
        case "renameTimeline":
            let targetId = try need(r.targetId, "targetId")
            let name = (r.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw EngineError(code: "invalid_name", message: "A timeline needs a name") }
            return try editProject(timelineId: targetId, actionName: "Rename Timeline", requestId: id) { timelines in
                guard let i = timelines.firstIndex(where: { $0.id == targetId }) else { return }
                timelines[i].name = name
            }
        case "deleteTimeline":
            return try deleteTimeline(try need(r.targetId, "targetId"), requestId: id)
        case "closeTimelineTab", "closeOtherTimelineTabs":
            return try closeTabs(keeping: request.command == "closeOtherTimelineTabs", targetId: try need(r.targetId, "targetId"), requestId: id)
        case "openAllTimelineTabs":
            guard file != nil else { throw EngineError(code: "no_project", message: "Open a project first") }
            let open = projectSummary().openTimelineIds
            file!.openTimelineIds = open + file!.timelines.map(\.id).filter { !open.contains($0) }
            return EngineResponse(id: id, ok: true, changed: false, project: projectSummary(), editState: editState)
        case "nestClips":
            return try nestClips(timelineId: try need(r.timelineId, "timelineId"), clipIds: Set(try need(r.clipIds, "clipIds")), requestId: id)
        case "nestTimeline":
            return try nestTimeline(timelineId: try need(r.timelineId, "timelineId"), childId: try need(r.targetId, "targetId"),
                                    frame: r.frame ?? 0, trackIndex: r.trackIndex, requestId: id)
        case "decomposeNest", "clipSettingsTargets", "pasteClipSettings":
            return try clipMenuCommand(request.command, r, requestId: id)

        // Clips
        case "rippleTrim":
            return try rippleTrim(r, requestId: id)
        case "roll":
            return try roll(r, requestId: id)
        case "slip":
            return try slip(r, requestId: id)
        case "moveClips":
            return try moveClips(r, requestId: id)
        case "rippleDelete":
            let ids = Set(try need(r.clipIds, "clipIds"))
            return try outcomeEdit(timelineId: try need(r.timelineId, "timelineId"), actionName: "Ripple Delete", requestId: id) { t, groups, markers in
                t.rippleDeleteClips(ids: ids, ripplingMarkers: markers, groups: groups)
            }
        case "rippleDeleteGap":
            let trackIndex = try need(r.trackIndex, "trackIndex"), frame = try need(r.frame, "frame")
            return try outcomeEdit(timelineId: try need(r.timelineId, "timelineId"), actionName: "Ripple Delete", requestId: id) { t, groups, markers in
                guard let gap = t.gap(trackIndex: trackIndex, at: frame) else { return .nothingToDelete }
                return t.rippleDeleteGap(gap, ripplingMarkers: markers, groups: groups)
            }
        case "deleteRange":
            return try deleteRange(r, requestId: id)
        case "copyClips", "cutClips":
            return try copyClips(r, cut: request.command == "cutClips", requestId: id)
        case "paste":
            return try paste(r, requestId: id)
        case "linkClips", "unlinkClips":
            let ids = Set(try need(r.clipIds, "clipIds")), link = request.command == "linkClips"
            if link, (try timeline(try need(r.timelineId, "timelineId"))).linkTargets(for: ids) == nil {
                throw EngineError(code: "refused", message: "Select clips of at least two kinds, such as video and audio, to link them")
            }
            return try edit(timelineId: try need(r.timelineId, "timelineId"), actionName: link ? "Link" : "Unlink", requestId: id) {
                if link { _ = $0.linkClips(ids: ids) } else { _ = $0.unlinkClips(ids: ids) }
            }
        case "setSpeed":
            let ids = try need(r.clipIds, "clipIds"), speed = try need(r.speed, "speed")
            guard speed.isFinite, (0.1...100).contains(speed) else {
                throw EngineError(code: "invalid_request", message: "Speed must be between 0.1× and 100×")
            }
            let timelineId = try need(r.timelineId, "timelineId")
            let current = try timeline(timelineId)
            if let reason = current.retimeRefusal(clipIds: current.speedEditTargetIds(for: ids)) {
                throw EngineError(code: "refused", message: reason)
            }
            return try edit(timelineId: timelineId, actionName: "Change Speed", requestId: id) {
                $0.setSpeed(speed, clipIds: ids, ripple: r.ripple ?? true)
            }
        case "selectForward":
            let t = try timeline(try need(r.timelineId, "timelineId"))
            guard let anchor = t.forwardSelectionAnchor(in: Set(r.clipIds ?? [])) ?? r.clipId else {
                return EngineResponse(id: id, ok: true, clipIds: [])
            }
            return EngineResponse(id: id, ok: true, clipIds: t.forwardSelection(from: anchor, allTracks: r.allTracks ?? false).sorted())
        case "trimToPlayhead":
            let ids = Set(try need(r.clipIds, "clipIds")), frame = try need(r.frame, "frame")
            let edge: TrimEdge = r.edge == "right" ? .right : .left
            let edits = try timeline(try need(r.timelineId, "timelineId")).trimToPlayheadEdits(clipIds: ids, frame: frame, edge: edge)
            let batch = Set(edits.map(\.clipId))
            return try edit(timelineId: try need(r.timelineId, "timelineId"),
                            actionName: edge == .left ? "Trim Start to Playhead" : "Trim End to Playhead", requestId: id) { t in
                for e in edits { t.trimClip(id: e.clipId, trimStartFrame: e.trimStartFrame, trimEndFrame: e.trimEndFrame, protecting: batch) }
            }
        default:
            return nil
        }
    }

    // MARK: Tracks

    private mutating func setTrackFlag(timelineId: String, trackId: String, flag: String, requestId: Int) throws -> EngineResponse {
        let current = try timeline(timelineId)
        guard let index = current.tracks.firstIndex(where: { $0.id == trackId }) else {
            throw EngineError(code: "track_not_found", message: "No track \(trackId)")
        }
        let track = current.tracks[index]
        let keyPath: WritableKeyPath<Track, Bool>, names: (on: String, off: String)
        switch flag {
        case "muted": (keyPath, names) = (\.muted, ("Mute Track", "Unmute Track"))
        case "hidden": (keyPath, names) = (\.hidden, ("Hide Track", "Show Track"))
        case "syncLocked":
            (keyPath, names) = (\.syncLocked, ("Sync Lock Track", "Unlock Track Sync"))
            if track.syncLocked, let clip = track.clips.first(where: { $0.multicamGroupId != nil }) {
                let name = (file?.multicamGroups ?? []).first { $0.id == clip.multicamGroupId }?.name ?? "Multicam"
                throw EngineError(code: "refused", message: "Can't unlock sync on a multicam track — \"\(name)\" stays aligned through it.")
            }
        default: throw EngineError(code: "invalid_request", message: "flag is muted, hidden or syncLocked")
        }
        let was = track[keyPath: keyPath]
        return try edit(timelineId: timelineId, actionName: was ? names.off : names.on, requestId: requestId) { t in
            t.tracks[index][keyPath: keyPath] = !was
        }
    }

    // MARK: Timelines

    private mutating func addTimeline(duplicating sourceId: String?, from activeId: String, requestId: Int) throws -> EngineResponse {
        let active = try timeline(activeId)
        let timelines = file?.timelines ?? []
        let added: Timeline
        if let sourceId {
            guard let copy = timelines.duplicate(of: sourceId) else { throw EngineError(code: "timeline_not_found", message: "No timeline \(sourceId)") }
            added = copy
        } else {
            added = timelines.newTimeline(name: nil, matching: active)
        }
        _ = try editProject(timelineId: activeId, actionName: sourceId == nil ? "New Timeline" : "Duplicate Timeline", requestId: requestId) {
            $0.append(added)
        }
        if let sourceId, let state = file?.viewStates?[sourceId] {
            if file!.viewStates == nil { file!.viewStates = [:] }
            file!.viewStates![added.id] = state
        }
        activateTimeline(added.id)
        var response = EngineResponse(id: requestId, ok: true, changed: true, project: projectSummary(), editState: editState)
        response.timelineId = added.id
        return response
    }

    private mutating func deleteTimeline(_ targetId: String, requestId: Int) throws -> EngineResponse {
        guard let timelines = file?.timelines, timelines.contains(where: { $0.id == targetId }) else {
            throw EngineError(code: "timeline_not_found", message: "No timeline \(targetId)")
        }
        guard timelines.count > 1 else {
            throw EngineError(code: "refused", message: "Can't delete every timeline — the project needs at least one.")
        }
        let open = file?.openTimelineIds ?? []
        let wasActive = (file?.activeTimelineId ?? timelines[0].id) == targetId
        let fallback = wasActive ? (open.first { $0 != targetId } ?? timelines.first { $0.id != targetId }!.id) : nil
        if let fallback { activateTimeline(fallback) }
        let recordedOn = fallback ?? file?.activeTimelineId ?? timelines[0].id
        _ = try editProject(timelineId: recordedOn, actionName: "Delete Timeline", requestId: requestId) {
            $0.removeAll { $0.id == targetId }
        }
        file!.openTimelineIds = file!.openTimelineIds?.filter { $0 != targetId }
        file!.viewStates?.removeValue(forKey: targetId)
        var response = EngineResponse(id: requestId, ok: true, changed: true, project: projectSummary(), editState: editState)
        response.timelineId = fallback
        return response
    }

    /// Closes a tab, or every tab but `targetId`. Not an undo step, as on the Mac.
    private mutating func closeTabs(keeping: Bool, targetId: String, requestId: Int) throws -> EngineResponse {
        guard file != nil else { throw EngineError(code: "no_project", message: "Open a project first") }
        let summary = projectSummary()
        var open = summary.openTimelineIds
        var front = summary.activeTimelineId
        if keeping {
            open = [targetId]
            front = targetId
        } else {
            guard open.count > 1, let index = open.firstIndex(of: targetId) else { return EngineResponse(id: requestId, ok: true) }
            if front == targetId { front = open[index == 0 ? 1 : index - 1] }
            open.remove(at: index)
        }
        file!.openTimelineIds = open
        activateTimeline(front)
        var response = EngineResponse(id: requestId, ok: true, changed: false, project: projectSummary(), editState: editState)
        response.timelineId = front
        return response
    }

    /// The clip menu's Decompose Nested Timeline and Paste Settings, behind one call site to keep the dispatcher's debug stack frame small.
    private mutating func clipMenuCommand(_ command: String, _ r: TimelineEditRequest, requestId: Int) throws -> EngineResponse {
        switch command {
        case "decomposeNest": return try decomposeNest(r, requestId: requestId)
        case "clipSettingsTargets": return try clipSettingsTargets(r, requestId: requestId)
        default: return try pasteClipSettings(r, requestId: requestId)
        }
    }

    private mutating func decomposeNest(_ r: TimelineEditRequest, requestId: Int) throws -> EngineResponse {
        guard let timelineId = r.timelineId, let clipId = r.clipId else {
            throw EngineError(code: "invalid_request", message: "decomposeNest requires timelineId and clipId")
        }
        var next = try timeline(timelineId)
        guard let result = next.decomposeNest(clipId: clipId, resolve: nestedResolver) else {
            throw EngineError(code: "refused", message: "Only a nested timeline clip can be decomposed")
        }
        var response = try edit(timelineId: timelineId, actionName: "Decompose Nested Timeline", requestId: requestId) { $0 = next }
        if result.discardedCarrierSettings { response.message = "Nest settings discarded. Undo to restore." }
        return response
    }

    private mutating func nestClips(timelineId: String, clipIds: Set<String>, requestId: Int) throws -> EngineResponse {
        let timelines = file?.timelines ?? []
        var next = try timeline(timelineId)
        guard let nest = next.nestClips(ids: clipIds, childName: timelines.uniqueTimelineName({ "Nest \($0)" }, startingAt: 1)) else {
            throw EngineError(code: "refused", message: "Select clips to nest them")
        }
        var response = try editProject(timelineId: timelineId, actionName: "Nest Clips", requestId: requestId) { all in
            guard let i = all.firstIndex(where: { $0.id == timelineId }) else { return }
            all[i] = next
            all.append(nest.child)
        }
        file!.openTimelineIds = projectSummary().openTimelineIds + [nest.child.id]
        response.project = projectSummary()
        response.clipIds = nest.carrierIds.sorted()
        return response
    }

    /// Drops timeline `childId` into the timeline as one nested clip at `frame`, as the Mac does from the media panel.
    private mutating func nestTimeline(timelineId: String, childId: String, frame: Int, trackIndex: Int?, requestId: Int) throws -> EngineResponse {
        let host = try timeline(timelineId)
        let child = try timeline(childId)
        let timelines = file?.timelines ?? []
        if let reason = host.nestRefusal(for: child, resolve: { id in timelines.first { $0.id == id } }) {
            throw EngineError(code: "refused", message: reason)
        }
        return try edit(timelineId: timelineId, actionName: "Nest Timeline", requestId: requestId) { t in
            let start = max(0, frame), duration = child.totalFrames
            let video = trackIndex.flatMap { t.tracks.indices.contains($0) && t.tracks[$0].type == .video ? $0 : nil }
                ?? t.insertTrack(Track(type: .video), at: 0)
            let audio = child.hasAudioClips ? t.resolveOrCreateAudioTrack(startFrame: start, duration: duration) : nil
            t.insertNestCarriers(for: child, start: start, duration: duration, videoIndex: video, audioIndex: audio)
        }
    }

    // MARK: Clip gestures

    private var nestedResolver: (String) -> Timeline? {
        let timelines = file?.timelines ?? []
        return { id in timelines.first { $0.id == id } }
    }

    private mutating func rippleTrim(_ r: TimelineEditRequest, requestId: Int) throws -> EngineResponse {
        guard let timelineId = r.timelineId, let clipId = r.clipId, let edge = r.edge.flatMap(TrimEdge.init(rawValue:)), let requested = r.deltaFrames else {
            throw EngineError(code: "invalid_request", message: "rippleTrim requires timelineId, clipId, edge and deltaFrames")
        }
        let current = try timeline(timelineId)
        let groups = file?.multicamGroups ?? []
        let linked = r.linked ?? true
        if let reason = current.rippleTrimRefusal(clipId: clipId, edge: edge, propagateToLinked: linked, groups: groups) {
            throw EngineError(code: "refused", message: reason)
        }
        var delta = requested
        var snapReply: SnapReply?
        if let loc = current.location(ofClip: clipId) {
            let clip = current.tracks[loc.trackIndex].clips[loc.clipIndex]
            let edgeFrame = edge == .left ? clip.startFrame : clip.endFrame
            let result = snapped(edgeFrame + delta, probes: [0], in: current, excluding: [clipId], request: r.snap)
            delta = result.position - edgeFrame
            snapReply = result.reply
        }
        let plan = current.planRippleTrim(clipId: clipId, edge: edge, deltaFrames: delta, propagateToLinked: linked, groups: groups)
        let ripples = ripplesMarkers
        var response = try edit(timelineId: timelineId, actionName: "Ripple Trim", requestId: requestId, preview: r.preview ?? false) { t in
            if let plan { t.applyRippleTrim(plan, leadClipId: clipId, ripplingMarkers: ripples) }
        }
        response.deltaFrames = delta
        response.snap = snapReply
        return response
    }

    private mutating func roll(_ r: TimelineEditRequest, requestId: Int) throws -> EngineResponse {
        guard let timelineId = r.timelineId, let leftId = r.clipId, let requested = r.deltaFrames else {
            throw EngineError(code: "invalid_request", message: "roll requires timelineId, clipId and deltaFrames")
        }
        let current = try timeline(timelineId)
        guard let rightId = r.rightClipId ?? current.rollPartner(ofClip: leftId) else {
            throw EngineError(code: "refused", message: "Roll needs two clips that touch at the cut")
        }
        var delta = requested
        var snapReply: SnapReply?
        if let cut = current.clip(id: leftId)?.endFrame {
            let result = snapped(cut + delta, probes: [0], in: current, excluding: [leftId, rightId], request: r.snap)
            delta = result.position - cut
            snapReply = result.reply
        }
        let roll = current.rollEdits(leftClipId: leftId, rightClipId: rightId, deltaFrames: delta,
                                     propagateToLinked: r.linked ?? true, nestedTimeline: nestedResolver)
        var response = try edit(timelineId: timelineId, actionName: "Roll Edit", requestId: requestId, preview: r.preview ?? false) {
            $0.applyRoll(roll.edits)
        }
        response.deltaFrames = roll.deltaFrames
        response.snap = snapReply
        return response
    }

    private mutating func slip(_ r: TimelineEditRequest, requestId: Int) throws -> EngineResponse {
        guard let timelineId = r.timelineId, let clipId = r.clipId, let requested = r.deltaFrames else {
            throw EngineError(code: "invalid_request", message: "slip requires timelineId, clipId and deltaFrames")
        }
        let current = try timeline(timelineId)
        guard let clip = current.clip(id: clipId) else { throw EngineError(code: "clip_not_found", message: "No clip \(clipId)") }
        if clip.multicamGroupId != nil {
            throw EngineError(code: "refused", message: "Can't slip a multicam clip — it would go out of sync with the group.")
        }
        guard clip.isSlipEligible else { throw EngineError(code: "refused", message: "Images and text have no source to slip") }
        let linked = r.linked ?? true
        let resolve = nestedResolver
        var after = current
        after.slipClip(id: clipId, deltaFrames: requested, propagateToLinked: linked, nestedTimeline: resolve)
        var response = try edit(timelineId: timelineId, actionName: "Slip Clip", requestId: requestId, preview: r.preview ?? false) {
            $0.slipClip(id: clipId, deltaFrames: requested, propagateToLinked: linked, nestedTimeline: resolve)
        }
        let slipped = after.clip(id: clipId) ?? clip
        let speed = max(clip.speed, 0.001)
        let applied = Int((Double(clip.trimStartFrame - slipped.trimStartFrame) / speed).rounded())
        let entry = manifest.entries.first { $0.id == clip.mediaRef }
        response.slipPreview = SlipPreview(
            clipId: clipId,
            path: projectURL.flatMap { entry?.expectedURL(projectURL: $0)?.path },
            inSeconds: slipped.sourceSeconds(atTimelineFrame: slipped.startFrame, fps: current.fps),
            outSeconds: slipped.sourceSeconds(atTimelineFrame: slipped.endFrame - 1, fps: current.fps),
            deltaFrames: applied
        )
        response.deltaFrames = applied
        return response
    }

    /// Drag of `clipIds` led by `leadClipId` that duplicates (Alt) and/or drops onto a new track, as on the Mac.
    private mutating func moveClips(_ r: TimelineEditRequest, requestId: Int) throws -> EngineResponse {
        guard let timelineId = r.timelineId, let clipIds = r.clipIds, let leadId = r.leadClipId, clipIds.contains(leadId), let requested = r.deltaFrames else {
            throw EngineError(code: "invalid_request", message: "moveClips requires timelineId, clipIds, leadClipId in clipIds and deltaFrames")
        }
        let current = try timeline(timelineId)
        guard let leadLoc = current.location(ofClip: leadId) else { throw EngineError(code: "clip_not_found", message: "No clip \(leadId)") }
        let duplicate = r.duplicate ?? false
        let leadTrack = leadLoc.trackIndex, leadType = current.tracks[leadTrack].type
        let leadStart = current.tracks[leadTrack].clips[leadLoc.clipIndex].startFrame
        let participants: [(clipId: String, trackIndex: Int, frame: Int)] = clipIds.compactMap { id in
            current.location(ofClip: id).map { (id, $0.trackIndex, current.tracks[$0.trackIndex].clips[$0.clipIndex].startFrame) }
        }
        let pinned = current.pinnedCompanionIds(leadClipId: leadId, leadTrackType: leadType)
        let probes = participants.flatMap { p -> [Int] in
            [p.frame - leadStart, p.frame - leadStart + (current.clip(id: p.clipId)?.durationFrames ?? 0)]
        }
        let snap = snapped(leadStart + requested, probes: probes, in: current, excluding: Set(clipIds), request: r.snap)
        let frameDelta = snap.position - leadStart
        if !duplicate, current.tracks.contains(where: { $0.clips.contains { clipIds.contains($0.id) && $0.multicamGroupId != nil } }) {
            throw EngineError(code: "multicam_unsupported", message: "Multicam clips can't be trimmed or moved here yet")
        }
        let count = participants.count
        let actionName: String
        if let insertIndex = r.newTrackAt {
            actionName = duplicate ? (count == 1 ? "Duplicate Clip to New Track" : "Duplicate Clips to New Track") : "Move Clip to New Track"
            var response = try edit(timelineId: timelineId, actionName: actionName, requestId: requestId, preview: r.preview ?? false) { t in
                let newIndex = t.insertTrack(Track(type: leadType), at: insertIndex)
                let moves = Timeline.newTrackMoves(participants: participants, frameDelta: frameDelta, leadTrack: leadTrack,
                                                   newTrackIndex: newIndex, pinned: pinned)
                Self.commit(t.resolvedMoves(moves), duplicate: duplicate, in: &t)
            }
            response.deltaFrames = frameDelta
            response.snap = snap.reply
            return response
        }
        let trackDelta = current.clampedTrackDelta(movers: participants.filter { !pinned.contains($0.clipId) }.map { ($0.clipId, $0.trackIndex) },
                                                   proposed: r.trackDelta ?? 0)
        actionName = duplicate ? (count == 1 ? "Duplicate Clip" : "Duplicate Clips") : (count > 1 ? "Move Clips" : "Move Clip")
        var newIds: [String] = []
        var response = try edit(timelineId: timelineId, actionName: actionName, requestId: requestId, preview: r.preview ?? false) { t in
            let moves = t.resolvedMoves(Timeline.translationMoves(participants: participants, frameDelta: frameDelta, trackDelta: trackDelta, pinned: pinned))
            newIds = Self.commit(moves, duplicate: duplicate, in: &t)
        }
        if duplicate { response.clipIds = newIds }
        response.deltaFrames = frameDelta
        response.snap = snap.reply
        return response
    }

    @discardableResult
    private static func commit(_ moves: [(clipId: String, toTrack: Int, toFrame: Int)], duplicate: Bool, in t: inout Timeline) -> [String] {
        if duplicate { return t.cloneClips(t.duplicatePlacements(moves)) }
        t.applyMoves(moves)
        return []
    }

    /// Runs a ripple delete that may refuse; a refusal is an error the editor shows, and nothing is recorded.
    private mutating func outcomeEdit(
        timelineId: String, actionName: String, requestId: Int,
        _ change: (inout Timeline, [MulticamSource], Bool) -> RippleDeleteOutcome
    ) throws -> EngineResponse {
        var next = try timeline(timelineId)
        switch change(&next, file?.multicamGroups ?? [], ripplesMarkers) {
        case .refused(let reason): throw EngineError(code: "refused", message: reason)
        case .nothingToDelete: return EngineResponse(id: requestId, ok: true, changed: false, project: projectSummary(), editState: editState)
        case .deleted: return try edit(timelineId: timelineId, actionName: actionName, requestId: requestId) { $0 = next }
        }
    }

    /// Removes `[startFrame, endFrame)` from the timeline: lifted (the range is left empty) or rippled closed.
    private mutating func deleteRange(_ r: TimelineEditRequest, requestId: Int) throws -> EngineResponse {
        guard let timelineId = r.timelineId, let start = r.startFrame, let end = r.endFrame, end > start else {
            throw EngineError(code: "invalid_request", message: "deleteRange requires timelineId and startFrame < endFrame")
        }
        var next = try timeline(timelineId)
        let range = FrameRange(start: max(0, start), end: end)
        let ripple = r.ripple ?? false
        if ripple {
            // Anchored on the top track with material in the range; sync-locked tracks ripple with it, as for clips.
            let anchor = next.tracks.firstIndex { $0.clips.contains { $0.startFrame < range.end && $0.endFrame > range.start } } ?? 0
            guard !next.tracks.isEmpty else { return EngineResponse(id: requestId, ok: true, changed: false, editState: editState) }
            if case .refused(let reason) = next.rippleDeleteRanges(onTrack: anchor, ranges: [range], ripplingMarkers: ripplesMarkers,
                                                                  multicamGroups: file?.multicamGroups ?? []) {
                throw EngineError(code: "refused", message: reason)
            }
        } else {
            for index in next.tracks.indices { next.clearRegion(trackIndex: index, start: range.start, end: range.end, pruning: false) }
        }
        return try edit(timelineId: timelineId, actionName: ripple ? "Ripple Delete" : "Lift", requestId: requestId) { $0 = next }
    }

    private mutating func copyClips(_ r: TimelineEditRequest, cut: Bool, requestId: Int) throws -> EngineResponse {
        guard let timelineId = r.timelineId, let ids = r.clipIds else {
            throw EngineError(code: "invalid_request", message: "copyClips requires timelineId and clipIds")
        }
        let entries = try timeline(timelineId).clipboardEntries(for: Set(ids))
        let json = String(decoding: try JSONEncoder().encode(entries), as: UTF8.self)
        var response = EngineResponse(id: requestId, ok: true, changed: false, editState: editState)
        if cut, !entries.isEmpty {
            response = try edit(timelineId: timelineId, actionName: "Cut", requestId: requestId) { $0.removeClips(ids: Set(ids)) }
        }
        response.clipboard = entries.isEmpty ? nil : json
        return response
    }

    /// Pastes clipboard clips with the anchor at `frame` on `trackIndex`, or on the Mac's playhead-paste track.
    private mutating func paste(_ r: TimelineEditRequest, requestId: Int) throws -> EngineResponse {
        guard let timelineId = r.timelineId, let text = r.clipboard, let frame = r.frame else {
            throw EngineError(code: "invalid_request", message: "paste requires timelineId, clipboard and frame")
        }
        let entries = try Self.clipboardEntries(text)
        let current = try timeline(timelineId)
        guard let trackIndex = r.trackIndex ?? current.pasteTrackIndex(for: entries) else {
            throw EngineError(code: "refused", message: "No track here takes these clips")
        }
        let paste = current.pastePlacements(entries, trackIndex: trackIndex, startFrame: frame, resolve: nestedResolver)
        if paste.placements.isEmpty, let refused = paste.refusedNests.first {
            let name = file?.timelines.first { $0.id == refused.mediaRef }?.name ?? "the timeline"
            throw EngineError(code: "refused", message: "Can't paste \"\(name)\" here — it would nest this timeline inside itself.")
        }
        guard !paste.placements.isEmpty else { throw EngineError(code: "refused", message: "No track here takes these clips") }
        var newIds: [String] = []
        var response = try edit(timelineId: timelineId, actionName: paste.placements.count == 1 ? "Paste Clip" : "Paste Clips", requestId: requestId) {
            newIds = $0.cloneClips(paste.placements)
        }
        response.clipIds = newIds
        return response
    }

    /// The selected clips Paste Settings would change from a right-click on `clipId`; none hides the menu item, as on the Mac.
    private func clipSettingsTargets(_ r: TimelineEditRequest, requestId: Int) throws -> EngineResponse {
        guard let timelineId = r.timelineId, let text = r.clipboard, let clipId = r.clipId else {
            throw EngineError(code: "invalid_request", message: "clipSettingsTargets requires timelineId, clipboard and clipId")
        }
        let t = try timeline(timelineId)
        guard let clicked = t.clip(id: clipId), let source = try Self.clipboardEntries(text).settingsSource(for: clicked.mediaType) else {
            return EngineResponse(id: requestId, ok: true, clipIds: [])
        }
        return EngineResponse(id: requestId, ok: true, clipIds: t.clipSettingsTargets(in: Self.timelineOrder(of: r.clipIds ?? [], in: t), from: source))
    }

    /// Applies the clipboard's one clip of the targets' media type to them, as the Mac's Paste Settings does.
    private mutating func pasteClipSettings(_ r: TimelineEditRequest, requestId: Int) throws -> EngineResponse {
        guard let timelineId = r.timelineId, let text = r.clipboard, let clipIds = r.clipIds else {
            throw EngineError(code: "invalid_request", message: "pasteClipSettings requires timelineId, clipboard and clipIds")
        }
        let current = try timeline(timelineId)
        guard let mediaType = clipIds.lazy.compactMap({ current.clip(id: $0)?.mediaType }).first,
              let source = try Self.clipboardEntries(text).settingsSource(for: mediaType) else {
            throw EngineError(code: "refused", message: "Copy one clip of the same type and try again.")
        }
        var next = current
        do {
            _ = try next.applyClipSettings(from: source, to: clipIds, measure: measurer(requestId))
        } catch {
            throw EngineError(code: "refused", message: "Select compatible clips and paste settings again.")
        }
        return try edit(timelineId: timelineId, actionName: "Paste Clip Settings", requestId: requestId) { $0 = next }
    }

    private static func clipboardEntries(_ text: String) throws -> [ClipClipboardEntry] {
        try JSONDecoder().decode([ClipClipboardEntry].self, from: Data(text.utf8))
    }

    /// `ids` ordered by track, then by start, as clips sit on the timeline.
    private static func timelineOrder(of ids: [String], in timeline: Timeline) -> [String] {
        let wanted = Set(ids)
        return timeline.tracks.flatMap { $0.clips.map(\.id).filter(wanted.contains) }
    }
}
