import Foundation
import VideroCore

/// One open `.videro` project. All timing and edit rules come from VideroCore.
public struct Engine {
    var projectURL: URL?
    var file: ProjectFile?
    var manifest = MediaManifest()
    var history = EditHistory()
    var edited = false
    /// The last get_transcript, so remove_words can check its word indices still apply.
    var lastTranscriptSession: TranscriptSession?
    /// The editor's Ripple Timeline Markers setting, which agent ripple edits follow.
    var ripplesMarkers = true
    /// The Audio tab's Minimum Pause and Speech Padding, which remove_silence and check_cuts default to.
    var silenceRemovalSettings = SilenceRemovalSettings.default
    /// Speech analysis kept across requests, so the Audio tab and the agent analyze each file once.
    let quietMasks = QuietMaskCache()
    /// Inspector drags shown in the preview before they are committed.
    var liveClips: [String: LiveClip] = [:]
    /// Timelines as they were when each queued video export was added, rendered by snapshot id.
    var exportSnapshots: [String: ExportSnapshot] = [:]
    /// Where callbacks such as text measurement go while a request is handled.
    let host: HostLink

    public init(host: HostLink = .unavailable) {
        self.host = host
    }

    public mutating func handle(line: String) -> EngineResponse {
        let request: EngineRequest
        do {
            request = try JSONDecoder().decode(EngineRequest.self, from: Data(line.utf8))
        } catch {
            return .failure(nil, EngineError(code: "invalid_request", message: "Request is not valid JSON for the engine protocol"))
        }
        do {
            if let response = try handleClipRequest(request) { return response }
            if let response = try handleAgentRequest(request) { return response }
            if let response = try handleTimelineRequest(request) { return response }
            if let response = try handleProjectRequest(request, line: line) { return response }
            if let response = try timelineEditCommand(line: line, request: request) { return response }
            throw EngineError(code: "unknown_command", message: "Unknown command \(request.command)")
        } catch let error as EngineError {
            return .failure(request.id, error)
        } catch {
            return .failure(request.id, EngineError(code: "internal", message: String(describing: error)))
        }
    }

    private mutating func handleClipRequest(_ request: EngineRequest) throws -> EngineResponse? {
        switch request.command {
        case "frame":
            if let snapshotId = request.snapshotId, let frame = request.frame {
                return EngineResponse(id: request.id, ok: true, frame: try exportFrame(snapshotId: snapshotId, frame: frame))
            }
            guard let timelineId = request.timelineId, let frame = request.frame else {
                throw EngineError(code: "invalid_request", message: "frame requires timelineId and frame")
            }
            return EngineResponse(id: request.id, ok: true, frame: try layers(timelineId: timelineId, frame: frame))
        case "sourceTimes":
            guard let timelineId = request.timelineId, let clips = request.clips,
                  clips.reduce(0, { $0 + $1.frames.count }) <= 100_000 else {
                throw EngineError(code: "invalid_request", message: "sourceTimes requires timelineId and at most 100000 frames")
            }
            return EngineResponse(id: request.id, ok: true, sourceTimes: try sourceTimes(timelineId: timelineId, clips: clips))
        case "split":
            guard let timelineId = request.timelineId, let clipIds = request.clipIds, let frame = request.frame else {
                throw EngineError(code: "invalid_request", message: "split requires timelineId, clipIds and frame")
            }
            return try split(timelineId: timelineId, clipIds: clipIds, frame: frame, requestId: request.id)
        case "delete":
            guard let timelineId = request.timelineId, let clipIds = request.clipIds else {
                throw EngineError(code: "invalid_request", message: "delete requires timelineId and clipIds")
            }
            return try delete(timelineId: timelineId, clipIds: Set(clipIds), requestId: request.id)
        case "trim":
            guard let timelineId = request.timelineId, let clipId = request.clipId,
                  let edge = request.edge.flatMap(TrimEdge.init(rawValue:)), let delta = request.deltaFrames else {
                throw EngineError(code: "invalid_request", message: "trim requires timelineId, clipId, edge (left/right) and deltaFrames")
            }
            return try trim(timelineId: timelineId, clipId: clipId, edge: edge, deltaFrames: delta,
                            linked: request.linked ?? true, preview: request.preview ?? false, snap: request.snap,
                            requestId: request.id)
        case "move":
            guard let timelineId = request.timelineId, let clipIds = request.clipIds, let lead = request.leadClipId,
                  clipIds.contains(lead), let delta = request.deltaFrames else {
                throw EngineError(code: "invalid_request", message: "move requires timelineId, clipIds, leadClipId in clipIds and deltaFrames")
            }
            return try move(timelineId: timelineId, clipIds: clipIds, leadClipId: lead, frameDelta: delta,
                            trackDelta: request.trackDelta ?? 0, preview: request.preview ?? false, snap: request.snap,
                            requestId: request.id)
        case "clipProperties":
            guard let timelineId = request.timelineId, let clipIds = request.clipIds, let frame = request.frame else {
                throw EngineError(code: "invalid_request", message: "clipProperties requires timelineId, clipIds and frame")
            }
            return try clipProperties(timelineId: timelineId, clipIds: clipIds, frame: frame, requestId: request.id)
        case "setClipProperty":
            guard let timelineId = request.timelineId, let clipIds = request.clipIds, !clipIds.isEmpty,
                  let frame = request.frame, let property = request.property else {
                throw EngineError(code: "invalid_request", message: "setClipProperty requires timelineId, clipIds, frame and property")
            }
            return try setClipProperty(timelineId: timelineId, clipIds: clipIds, frame: frame, property: property,
                                       value: request.value, x: request.x, y: request.y, reset: request.reset ?? false,
                                       live: request.live ?? false, requestId: request.id)
        case "toggleKeyframe":
            guard let timelineId = request.timelineId, let clipId = request.clipId, let frame = request.frame,
                  let property = request.keyframeProperty.flatMap(AnimatableProperty.init(rawValue:)) else {
                throw EngineError(code: "invalid_request", message: "toggleKeyframe requires timelineId, clipId, frame and keyframeProperty")
            }
            return try toggleKeyframe(timelineId: timelineId, clipId: clipId, property: property, frame: frame, requestId: request.id)
        case "inspectorCancel":
            for id in request.clipIds ?? [] { liveClips[id] = nil }
            return EngineResponse(id: request.id, ok: true)
        case "textLayout", "clipTexts", "text":
            return try handleTextCommand(request)
        default:
            return nil
        }
    }

    private mutating func handleAgentRequest(_ request: EngineRequest) throws -> EngineResponse? {
        switch request.command {
        case "listChats":
            var response = EngineResponse(id: request.id, ok: true)
            response.chats = try chats()
            return response
        case "appendChat":
            guard let chatId = request.chatId, let messages = request.messages else {
                throw EngineError(code: "invalid_request", message: "appendChat requires chatId and messages")
            }
            try appendChat(id: chatId, messages: messages)
            return EngineResponse(id: request.id, ok: true)
        case "deleteChat":
            guard let chatId = request.chatId else {
                throw EngineError(code: "invalid_request", message: "deleteChat requires chatId")
            }
            try deleteChat(id: chatId)
            return EngineResponse(id: request.id, ok: true)
        case "mediaMentions", "clipMentions", "rangeMention", "mentionHint":
            return try handleMentionCommand(request)
        case "agentModels":
            var response = EngineResponse(id: request.id, ok: true)
            response.agentModels = AgentModelInfo.all
            return response
        case "listTools":
            var response = EngineResponse(id: request.id, ok: true)
            response.toolsJSON = agentJSONString(SharedToolDefinitions.all.map(\.listing))
            response.instructions = ChatTurn.instructions
            return response
        case "callTool":
            guard let tool = request.tool, let timelineId = request.timelineId, let frame = request.frame,
                  let transcriptDirectory = request.transcriptDirectory else {
                throw EngineError(code: "invalid_request", message: "callTool requires tool, timelineId, frame and transcriptDirectory")
            }
            return try callTool(tool, argumentsJSON: request.arguments ?? "{}", timelineId: timelineId, frame: frame,
                                transcriptDirectory: URL(fileURLWithPath: transcriptDirectory, isDirectory: true),
                                skillDirectories: (request.skillDirectories ?? []).map { URL(fileURLWithPath: $0, isDirectory: true) },
                                requestId: request.id)
        default:
            return nil
        }
    }

    private mutating func handleTimelineRequest(_ request: EngineRequest) throws -> EngineResponse? {
        switch request.command {
        case "adjustLayout", "lut", "clipLooks", "adjust":
            return try handleAdjustCommand(request)
        case "exportOptions", "exportSummary", "prepareExport", "releaseExport":
            return try handleExportCommand(request)
        case "addMarker", "updateMarker", "moveMarker", "deleteMarkers", "markerRequests", "markerRequestProgress":
            return try handleMarkerCommand(request)
        case "setRipplesMarkers":
            guard let ripplesMarkers = request.ripplesMarkers else {
                throw EngineError(code: "invalid_request", message: "setRipplesMarkers requires ripplesMarkers")
            }
            self.ripplesMarkers = ripplesMarkers
            return EngineResponse(id: request.id, ok: true)
        case "applyVoiceNote":
            guard var marker = request.marker, let note = request.voiceNote,
                  let color = request.colorHex.flatMap(TextStyle.RGBA.init(hex:)) else {
                throw EngineError(code: "invalid_request", message: "applyVoiceNote requires marker, voiceNote and colorHex")
            }
            marker.applyVoiceNote(note, color: color)
            var response = EngineResponse(id: request.id, ok: true)
            response.marker = marker
            return response
        case "parseTimecodes":
            guard let fps = request.fps, fps > 0, let texts = request.texts, texts.count <= 10_000 else {
                throw EngineError(code: "invalid_request", message: "parseTimecodes requires fps > 0 and at most 10000 texts")
            }
            var response = EngineResponse(id: request.id, ok: true)
            response.frames = texts.map { parseTimecode($0, fps: fps) }
            return response
        case "activateTimeline":
            guard let timelineId = request.timelineId else {
                throw EngineError(code: "invalid_request", message: "activateTimeline requires timelineId")
            }
            _ = try timeline(timelineId)
            activateTimeline(timelineId)
            return EngineResponse(id: request.id, ok: true)
        case "undo":
            return try restore(history.undo().map { ($0.before, $0.timelineId, $0.actionName) }, requestId: request.id)
        case "redo":
            return try restore(history.redo().map { ($0.after, $0.timelineId, $0.actionName) }, requestId: request.id)
        default:
            return nil
        }
    }

    private mutating func handleProjectRequest(_ request: EngineRequest, line: String) throws -> EngineResponse? {
        switch request.command {
        case "open":
            guard let path = request.path, !path.isEmpty else {
                throw EngineError(code: "invalid_request", message: "open requires path")
            }
            return EngineResponse(id: request.id, ok: true, project: try open(path: path))
        case "newProject":
            guard let path = request.path, !path.isEmpty else {
                throw EngineError(code: "invalid_request", message: "newProject requires path")
            }
            return EngineResponse(id: request.id, ok: true, project: try newProject(path: path))
        case let command where Self.mediaLibraryCommands.contains(command):
            return try mediaLibraryCommand(line: line, command: command, requestId: request.id)
        case let command where Self.transcriptIndexCommands.contains(command):
            return try transcriptIndexCommand(line: line, requestId: request.id)
        case let command where Self.captionsCommands.contains(command):
            return try captionsCommand(line: line, command: command, requestId: request.id)
        case let command where Self.silenceCommands.contains(command):
            return try silenceCommand(line: line, command: command, requestId: request.id)
        case "addToTimeline":
            guard let timelineId = request.timelineId, let mediaIds = request.mediaIds, !mediaIds.isEmpty,
                  let frame = request.frame, frame >= 0 else {
                throw EngineError(code: "invalid_request", message: "addToTimeline requires timelineId, mediaIds and frame >= 0")
            }
            return try addToTimeline(timelineId: timelineId, mediaIds: mediaIds, frame: frame, trackIndex: request.trackIndex,
                                     ripple: request.ripple ?? false, segments: try Self.segments(request.segments), requestId: request.id)
        case "save":
            try save()
            return EngineResponse(id: request.id, ok: true, editState: editState)
        case "audioPlan":
            guard let timelineId = request.timelineId else {
                throw EngineError(code: "invalid_request", message: "audioPlan requires timelineId")
            }
            return EngineResponse(id: request.id, ok: true, audioPlan: try audioPlan(timelineId: timelineId))
        case "applyTimelineSettings":
            return try applyTimelineSettings(request)
        case "timecodes":
            guard let fps = request.fps, fps > 0, let frames = request.frames, frames.count <= 10_000 else {
                throw EngineError(code: "invalid_request", message: "timecodes requires fps > 0 and at most 10000 frames")
            }
            return EngineResponse(id: request.id, ok: true, timecodes: frames.map { formatTimecode(frame: $0, fps: fps) })
        default:
            return nil
        }
    }

    mutating func open(path: String) throws -> ProjectSummary {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let projectData: Data
        do {
            projectData = try Data(contentsOf: url.appendingPathComponent(ProjectPackage.timelineFilename))
        } catch {
            throw EngineError(code: "project_unreadable", message: "Cannot read \(ProjectPackage.timelineFilename)")
        }
        let file: ProjectFile
        do {
            file = try ProjectFile.decode(projectData)
        } catch {
            throw EngineError(code: "project_malformed", message: String(describing: error))
        }
        let manifestURL = url.appendingPathComponent(ProjectPackage.manifestFilename)
        var manifest = MediaManifest()
        if FileManager.default.fileExists(atPath: manifestURL.path) {
            do {
                manifest = try JSONDecoder().decode(MediaManifest.self, from: Data(contentsOf: manifestURL))
            } catch {
                throw EngineError(code: "manifest_malformed", message: String(describing: error))
            }
        }
        self.projectURL = url
        self.file = file
        self.manifest = manifest
        self.history.removeAll()
        self.lastTranscriptSession = nil
        self.silenceRemovalSettings = .default
        self.edited = false
        return projectSummary()
    }

    var editState: EditState {
        EditState(edited: edited, undoActionName: history.undoActionName, redoActionName: history.redoActionName)
    }

    func projectSummary() -> ProjectSummary {
        let file = file!, url = projectURL!
        let active = file.activeTimelineId.flatMap { id in file.timelines.first { $0.id == id } } ?? file.timelines[0]
        let ids = Set(file.timelines.map(\.id))
        let open = (file.openTimelineIds ?? []).filter { ids.contains($0) }
        return ProjectSummary(
            path: url.path,
            activeTimelineId: active.id,
            openTimelineIds: open.contains(active.id) ? open : open + [active.id],
            timelines: file.timelines.map(timelineSummary),
            media: manifest.entries.map { entry in
                let path = entry.expectedURL(projectURL: url).map(\.path).flatMap {
                    FileManager.default.fileExists(atPath: $0) ? $0 : nil
                }
                let aspect: Double? = entry.sourceWidth.flatMap { w in
                    entry.sourceHeight.flatMap { h in w > 0 && h > 0 ? Double(w) / Double(h) : nil }
                }
                return MediaSummary(id: entry.id, name: entry.name, type: entry.type.rawValue,
                                    durationSeconds: entry.duration, path: path, sourceAspect: aspect,
                                    hasAudio: MediaInfo(entry: entry).hasAudio, folderId: entry.folderId)
            },
            folders: manifest.folders,
            editState: editState
        )
    }

    private func timelineSummary(_ timeline: Timeline) -> TimelineSummary {
        let url = projectURL!
        let entries = Dictionary(manifest.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return TimelineSummary(
            id: timeline.id,
            name: timeline.name,
            fps: timeline.fps,
            width: timeline.width,
            height: timeline.height,
            durationFrames: timeline.displayFrames,
            durationTimecode: formatTimecode(frame: timeline.displayFrames, fps: timeline.fps),
            outputColorSpace: timeline.outputColorSpace.rawValue,
            outputColorSpaceName: timeline.outputColorSpace.displayName,
            tracks: timeline.tracks.enumerated().map { index, track in
                TrackSummary(
                    id: track.id,
                    type: track.type.rawValue,
                    designation: timeline.trackDesignation(at: index),
                    name: track.name,
                    hidden: track.hidden,
                    muted: track.muted,
                    syncLocked: track.syncLocked,
                    height: Double(track.displayHeight),
                    clips: track.clips.map { clip in
                        var summary = Self.summary(of: clip, in: timeline, entry: entries[clip.mediaRef], projectURL: url)
                        if clip.sourceClipType == .sequence, let child = file?.timelines.first(where: { $0.id == clip.mediaRef }) {
                            summary.name = child.name
                        }
                        return summary
                    }
                )
            },
            markers: timeline.markers.sorted(by: TimelineMarker.displayOrder),
            folderId: timeline.folderId
        )
    }

    // MARK: Editing

    mutating func edit(
        timelineId: String,
        actionName: String,
        requestId: Int,
        preview: Bool = false,
        _ change: (inout Timeline) throws -> Void
    ) throws -> EngineResponse {
        guard file != nil else { throw EngineError(code: "no_project", message: "Open a project first") }
        guard let index = file!.timelines.firstIndex(where: { $0.id == timelineId }) else {
            throw EngineError(code: "timeline_not_found", message: "No timeline \(timelineId)")
        }
        if preview {
            let before = file!.timelines[index]
            var copy = before
            try change(&copy)
            var response = EngineResponse(id: requestId, ok: true, changed: copy != before, editState: editState)
            response.previewTimeline = timelineSummary(copy)
            return response
        }
        return try editProject(timelineId: timelineId, actionName: actionName, requestId: requestId) { timelines in
            try change(&timelines[index])
        }
    }

    /// Applies `write` to each clip as one undoable action, or with `live` only shows it in the preview until committed.
    mutating func editClips(
        timelineId: String,
        clipIds: [String],
        actionName: String,
        live: Bool,
        requestId: Int,
        _ write: (inout Clip) throws -> Void
    ) throws -> EngineResponse {
        let ids = Set(clipIds)
        if live {
            let timeline = try timeline(timelineId)
            var staged: [String: LiveClip] = [:]
            for id in ids {
                guard let base = timeline.clip(id: id) else { throw EngineError(code: "clip_not_found", message: "No clip \(id)") }
                var changed = base
                try write(&changed)
                staged[id] = LiveClip(base: base, live: changed)
            }
            liveClips.merge(staged) { $1 }
            return EngineResponse(id: requestId, ok: true)
        }
        for id in ids { liveClips[id] = nil }
        return try edit(timelineId: timelineId, actionName: actionName, requestId: requestId) { timeline in
            for ti in timeline.tracks.indices {
                for ci in timeline.tracks[ti].clips.indices where ids.contains(timeline.tracks[ti].clips[ci].id) {
                    try write(&timeline.tracks[ti].clips[ci])
                }
            }
        }
    }

    /// The clip a frame shows: its live version while a drag of the same committed clip is under way.
    func liveClip(_ committed: Clip) -> Clip {
        guard let live = liveClips[committed.id], live.base == committed else { return committed }
        return live.live
    }

    /// Changes any of the project's timelines as one undoable action made on `timelineId`.
    mutating func editProject(
        timelineId: String,
        actionName: String,
        requestId: Int,
        _ change: (inout [Timeline]) throws -> Void
    ) throws -> EngineResponse {
        try editDocument(timelineId: timelineId, actionName: actionName, requestId: requestId) { timelines, _ in try change(&timelines) }
    }

    /// Changes the timelines and the media library together as one undoable action made on `timelineId`.
    mutating func editDocument(
        timelineId: String,
        actionName: String,
        requestId: Int,
        _ change: (inout [Timeline], inout MediaManifest) throws -> Void
    ) throws -> EngineResponse {
        guard file != nil else { throw EngineError(code: "no_project", message: "Open a project first") }
        let before = EditHistory.Snapshot(timelines: file!.timelines, manifest: manifest)
        var timelines = before.timelines, library = before.manifest
        try change(&timelines, &library)
        file!.timelines = timelines
        manifest = library
        let changed = history.record(actionName, timelineId: timelineId, before: before,
                                     after: EditHistory.Snapshot(timelines: timelines, manifest: library))
        if changed { edited = true }
        return EngineResponse(id: requestId, ok: true, changed: changed, project: projectSummary(), editState: editState)
    }

    /// Splits at `frame` on each track holding one of `clipIds` under that frame, plus linked partners.
    private mutating func split(timelineId: String, clipIds: [String], frame: Int, requestId: Int) throws -> EngineResponse {
        let wanted = Set(clipIds)
        var trackIndices: [Int] = []
        if let timeline = file?.timelines.first(where: { $0.id == timelineId }) {
            for (index, track) in timeline.tracks.enumerated()
            where track.clips.contains(where: { wanted.contains($0.id) && frame > $0.startFrame && frame < $0.endFrame }) {
                trackIndices.append(index)
            }
        }
        var rightIds: [String] = []
        let actionName = trackIndices.count > 1 ? "Split Clips" : "Split Clip"
        var response = try edit(timelineId: timelineId, actionName: actionName, requestId: requestId) { timeline in
            rightIds = timeline.splitClips(at: trackIndices.map { (trackIndex: $0, atFrame: frame) })
        }
        response.clipIds = rightIds
        return response
    }

    private mutating func delete(timelineId: String, clipIds: Set<String>, requestId: Int) throws -> EngineResponse {
        let count = file?.timelines.first(where: { $0.id == timelineId })?.tracks
            .reduce(0) { $0 + $1.clips.filter { clipIds.contains($0.id) }.count } ?? 0
        return try edit(timelineId: timelineId, actionName: count == 1 ? "Remove Clip" : "Remove Clips", requestId: requestId) {
            $0.removeClips(ids: clipIds)
        }
    }

    private func refuseMulticam(_ clipIds: [String], in timeline: Timeline) throws {
        let ids = Set(clipIds)
        if timeline.tracks.contains(where: { $0.clips.contains { ids.contains($0.id) && $0.multicamGroupId != nil } }) {
            throw EngineError(code: "multicam_unsupported", message: "Multicam clips can't be trimmed or moved here yet")
        }
    }

    /// Snaps `position` (with `probes` offsets) the way the Mac timeline does, against everything not being dragged.
    func snapped(
        _ position: Int, probes: [Int], in timeline: Timeline, excluding: Set<String>, excludingMarkerId: String? = nil,
        request: SnapRequest?
    ) -> (position: Int, reply: SnapReply?) {
        guard let request, request.pixelsPerFrame > 0, request.pixelsPerFrame.isFinite else { return (position, nil) }
        let targets = SnapEngine.collectTargets(
            tracks: timeline.tracks,
            playheadFrame: request.playheadFrame,
            excludeClipIds: excluding,
            includePlayhead: true,
            markerFrames: Array(Set(timeline.markers.filter { $0.id != excludingMarkerId }.flatMap(\.snapFrames))).sorted()
        )
        var state = SnapEngine.SnapState(currentlySnappedTo: request.snappedTo, currentProbeOffset: request.probeOffset ?? 0)
        guard let snap = SnapEngine.findSnap(
            position: position, probeOffsets: probes, targets: targets, state: &state,
            baseThreshold: Snap.thresholdPixels, pixelsPerFrame: request.pixelsPerFrame
        ) else {
            return (position, SnapReply(frame: nil, snappedTo: nil, probeOffset: 0))
        }
        return (snap.frame - snap.probeOffset, SnapReply(frame: snap.frame, snappedTo: state.currentlySnappedTo, probeOffset: state.currentProbeOffset))
    }

    private mutating func trim(
        timelineId: String, clipId: String, edge: TrimEdge, deltaFrames requestedDelta: Int, linked: Bool, preview: Bool,
        snap: SnapRequest?, requestId: Int
    ) throws -> EngineResponse {
        var deltaFrames = requestedDelta
        var snapReply: SnapReply?
        if let timeline = file?.timelines.first(where: { $0.id == timelineId }), let loc = timeline.location(ofClip: clipId) {
            let clip = timeline.tracks[loc.trackIndex].clips[loc.clipIndex]
            let edgeFrame = edge == .left ? clip.startFrame : clip.endFrame
            let result = snapped(edgeFrame + deltaFrames, probes: [0], in: timeline, excluding: [clipId], request: snap)
            deltaFrames = result.position - edgeFrame
            snapReply = result.reply
        }
        let timelines = file?.timelines ?? []
        let nested: (String) -> Timeline? = { id in timelines.first { $0.id == id } }
        let edits = timelines.first(where: { $0.id == timelineId })?.trimEdits(
            clipId: clipId, edge: edge, deltaFrames: deltaFrames, propagateToLinked: linked, nestedTimeline: nested
        ) ?? []
        if let timeline = timelines.first(where: { $0.id == timelineId }) {
            try refuseMulticam(edits.map(\.clipId), in: timeline)
        }
        let batch = Set(edits.map(\.clipId))
        var response = try edit(timelineId: timelineId, actionName: edits.count > 1 ? "Trim Clips" : "Trim Clip",
                                requestId: requestId, preview: preview) { timeline in
            for e in edits {
                timeline.trimClip(id: e.clipId, trimStartFrame: e.trimStartFrame, trimEndFrame: e.trimEndFrame, protecting: batch)
            }
        }
        response.deltaFrames = deltaFrames
        response.snap = snapReply
        return response
    }

    /// Rigid drag of `clipIds` led by `leadClipId`, with the Mac editor's pinning and track clamping.
    private mutating func move(
        timelineId: String, clipIds: [String], leadClipId: String, frameDelta requestedDelta: Int, trackDelta: Int, preview: Bool,
        snap: SnapRequest?, requestId: Int
    ) throws -> EngineResponse {
        var frameDelta = requestedDelta
        var snapReply: SnapReply?
        var moves: [(clipId: String, toTrack: Int, toFrame: Int)] = []
        if let timeline = file?.timelines.first(where: { $0.id == timelineId }),
           let leadLocation = timeline.location(ofClip: leadClipId) {
            try refuseMulticam(clipIds, in: timeline)
            let pinned = timeline.pinnedCompanionIds(leadClipId: leadClipId, leadTrackType: timeline.tracks[leadLocation.trackIndex].type)
            let participants: [(clipId: String, trackIndex: Int, frame: Int)] = clipIds.compactMap { id in
                timeline.location(ofClip: id).map { (id, $0.trackIndex, timeline.tracks[$0.trackIndex].clips[$0.clipIndex].startFrame) }
            }
            // Any dragged clip's start or end can drive the snap, as on the Mac.
            let leadStart = timeline.tracks[leadLocation.trackIndex].clips[leadLocation.clipIndex].startFrame
            let probes = participants.flatMap { p -> [Int] in
                let clip = timeline.location(ofClip: p.clipId).map { timeline.tracks[$0.trackIndex].clips[$0.clipIndex] }
                return [p.frame - leadStart, p.frame - leadStart + (clip?.durationFrames ?? 0)]
            }
            let result = snapped(leadStart + frameDelta, probes: probes, in: timeline, excluding: Set(clipIds), request: snap)
            frameDelta = result.position - leadStart
            snapReply = result.reply
            let clampedTrackDelta = timeline.clampedTrackDelta(
                movers: participants.filter { !pinned.contains($0.clipId) }.map { ($0.clipId, $0.trackIndex) },
                proposed: trackDelta
            )
            moves = timeline.resolvedMoves(Timeline.translationMoves(
                participants: participants, frameDelta: frameDelta, trackDelta: clampedTrackDelta, pinned: pinned
            ))
        }
        var response = try edit(timelineId: timelineId, actionName: clipIds.count > 1 ? "Move Clips" : "Move Clip",
                                requestId: requestId, preview: preview) { timeline in
            timeline.applyMoves(moves)
        }
        response.deltaFrames = frameDelta
        response.snap = snapReply
        return response
    }

    private func clipProperties(timelineId: String, clipIds: [String], frame: Int, requestId: Int) throws -> EngineResponse {
        let timeline = try timeline(timelineId)
        var response = EngineResponse(id: requestId, ok: true)
        let audible = clipIds.compactMap { timeline.clip(id: $0) }.filter { $0.supportsKeyframes(for: .volume) }
        let bounds = { (range: ClosedRange<Double>) in [range.lowerBound, range.upperBound] }
        response.propertyRanges = [
            "opacity": bounds(Clip.opacityRange), "volumeDb": bounds(Clip.volumeDbRange), "position": bounds(Clip.positionRange),
            "rotation": bounds(Clip.rotationRange), "scale": bounds(Clip.scaleRange), "textSize": bounds(TextStyle.fontSizeRange),
            "tilt": bounds(Transform.tiltRotationRange), "fade": [0, Clip.fadeLimitSeconds(of: audible, fps: timeline.fps)],
        ]
        response.clipProperties = try clipIds.map { id in
            guard let location = timeline.location(ofClip: id) else {
                throw EngineError(code: "clip_not_found", message: "No clip \(id)")
            }
            let clip = timeline.tracks[location.trackIndex].clips[location.clipIndex]
            let topLeft = clip.supportsKeyframes(for: .position) ? clip.topLeftAt(frame: frame) : nil
            let isText = clip.mediaType == .text, hasAudio = clip.supportsKeyframes(for: .volume)
            let animated = [AnimatableProperty.opacity, .volume, .position, .rotation, .scale].filter { clip.hasActiveKeyframes(for: $0) }
            return ClipPropertyValues(
                clipId: id,
                opacity: clip.supportsKeyframes(for: .opacity) ? clip.rawOpacityAt(frame: frame) : nil,
                volumeDb: hasAudio ? clip.inspectorVolumeDb(at: frame) : nil,
                x: topLeft?.x,
                y: topLeft?.y,
                rotation: clip.supportsKeyframes(for: .rotation) ? clip.rotationAt(frame: frame) : nil,
                scale: clip.supportsKeyframes(for: .scale) && !isText ? clip.sizeAt(frame: frame).width : nil,
                textSize: isText ? clip.textSize(at: frame) : nil,
                tiltX: isText ? clip.transform.rotationX : nil,
                tiltY: isText ? clip.transform.rotationY : nil,
                fadeIn: hasAudio ? clip.fadeSeconds(.left, fps: timeline.fps) : nil,
                fadeOut: hasAudio ? clip.fadeSeconds(.right, fps: timeline.fps) : nil,
                animated: animated.map(\.rawValue),
                keyframes: Dictionary(uniqueKeysWithValues: animated.map { ($0.rawValue, clip.keyframeFrames(for: $0).sorted()) }),
                startFrame: clip.startFrame,
                endFrame: clip.endFrame
            )
        }
        return response
    }

    /// Sets or resets one inspector property on every clip, as one undo step; animated clips get a keyframe at `frame`.
    private mutating func setClipProperty(
        timelineId: String, clipIds: [String], frame: Int, property: ClipProperty,
        value: Double?, x: Double?, y: Double?, reset: Bool, live: Bool, requestId: Int
    ) throws -> EngineResponse {
        let timeline = try timeline(timelineId)
        let clips = try clipIds.map { id in
            guard let clip = timeline.clip(id: id) else { throw EngineError(code: "clip_not_found", message: "No clip \(id)") }
            return clip
        }
        func number(_ range: ClosedRange<Double>, _ unit: String) throws -> Double {
            guard let value, value.isFinite, range.contains(value) else {
                throw EngineError(code: "invalid_value", message: "\(property.rawValue) must be between \(range.lowerBound) and \(range.upperBound)\(unit)")
            }
            return value
        }
        let canvasWidth = Double(timeline.width), canvasHeight = Double(timeline.height)
        let measure = measurer(requestId)
        let accepts: (Clip) -> Bool
        let actionName: String
        let write: (inout Clip) throws -> Void
        switch property {
        case .opacity:
            accepts = { $0.supportsKeyframes(for: .opacity) }
            if reset {
                (actionName, write) = ("Reset Opacity", { $0.resetOpacity() })
            } else {
                let value = try number(Clip.opacityRange, "")
                (actionName, write) = ("Change Opacity", { $0.setOpacity(value, at: frame) })
            }
        case .volume:
            accepts = { $0.supportsKeyframes(for: .volume) }
            if reset {
                (actionName, write) = ("Reset Volume", { $0.resetVolume() })
            } else {
                let value = try number(Clip.volumeDbRange, " dB")
                (actionName, write) = ("Change Volume", { $0.setVolume(db: value, at: frame) })
            }
        case .position:
            accepts = { $0.supportsKeyframes(for: .position) }
            if reset {
                (actionName, write) = ("Reset Position", { $0.resetPosition() })
            } else {
                guard x != nil || y != nil, [x, y].allSatisfy({ $0.map { $0.isFinite && Clip.positionRange.contains($0) } ?? true }) else {
                    throw EngineError(code: "invalid_value", message: "position needs x or y between -10 and 10")
                }
                (actionName, write) = ("Change Position", { $0.setPosition(x: x, y: y, at: frame) })
            }
        case .rotation:
            accepts = { $0.supportsKeyframes(for: .rotation) }
            if reset {
                (actionName, write) = ("Reset Rotation", { $0.resetRotation() })
            } else {
                let value = try number(Clip.rotationRange, " degrees")
                (actionName, write) = ("Change Rotation", { $0.setRotation(value, at: frame) })
            }
        case .scale:
            accepts = { $0.supportsKeyframes(for: .scale) && $0.mediaType != .text }
            guard !reset else { throw EngineError(code: "invalid_request", message: "scale has no reset") }
            let value = try number(Clip.scaleRange, " canvas widths")
            let aspects = Dictionary(uniqueKeysWithValues: clips.map { ($0.id, canvasAspect(of: $0, in: timeline) ?? 1) })
            (actionName, write) = ("Change Scale", { $0.setScale(value, at: frame, canvasAspect: aspects[$0.id] ?? 1) })
        case .textSize:
            accepts = { $0.mediaType == .text }
            if reset {
                (actionName, write) = ("Reset Text Size", { clip in
                    try clip.resetTextSize(to: (clip.textFillMode ?? .color).styleDefaults.fontSize,
                                           canvasWidth: canvasWidth, canvasHeight: canvasHeight, measure: measure)
                })
            } else {
                let value = try number(TextStyle.fontSizeRange, " pt")
                (actionName, write) = ("Change Text Size", {
                    try $0.setTextSize(value, at: frame, canvasWidth: canvasWidth, canvasHeight: canvasHeight, measure: measure)
                })
            }
        case .tiltX, .tiltY:
            accepts = { $0.mediaType == .text }
            if reset {
                (actionName, write) = ("Reset Text Tilt", { $0.resetTilt() })
            } else {
                let value = try number(Transform.tiltRotationRange, " degrees")
                let axis: WritableKeyPath<Transform, Double> = property == .tiltX ? \.rotationX : \.rotationY
                (actionName, write) = ("Change Text Tilt", { $0.transform[keyPath: axis] = value })
            }
        case .fadeIn, .fadeOut:
            accepts = { $0.supportsKeyframes(for: .volume) }
            let edge: FadeEdge = property == .fadeIn ? .left : .right
            let label = property == .fadeIn ? "Fade In" : "Fade Out"
            if reset {
                (actionName, write) = ("Reset \(label)", { $0.setFade(edge, frames: 0) })
            } else {
                let seconds = try number(0...Clip.fadeLimitSeconds(of: clips, fps: timeline.fps), " seconds")
                let frames = Clip.fadeFrames(seconds: seconds, fps: timeline.fps)
                (actionName, write) = ("Change \(label)", { $0.setFade(edge, frames: frames) })
            }
        }
        if let clip = clips.first(where: { !accepts($0) }) {
            throw EngineError(code: "property_unsupported", message: "Clip \(clip.id) has no \(property.rawValue)")
        }
        return try editClips(timelineId: timelineId, clipIds: clipIds, actionName: actionName, live: live, requestId: requestId, write)
    }

    /// Adds a keyframe holding the current value at `frame`, or removes the one already there.
    private mutating func toggleKeyframe(
        timelineId: String, clipId: String, property: AnimatableProperty, frame: Int, requestId: Int
    ) throws -> EngineResponse {
        guard let clip = try timeline(timelineId).clip(id: clipId) else {
            throw EngineError(code: "clip_not_found", message: "No clip \(clipId)")
        }
        guard clip.supportsKeyframes(for: property), clip.contains(timelineFrame: frame) else {
            throw EngineError(code: "property_unsupported", message: "Clip \(clipId) can't take a \(property.rawValue) keyframe at frame \(frame)")
        }
        if clip.keyframeFrames(for: property).contains(frame) {
            return try editClips(timelineId: timelineId, clipIds: [clipId], actionName: "Delete Keyframe", live: false, requestId: requestId) {
                $0.removeKeyframe(for: property, at: frame)
            }
        }
        return try editClips(timelineId: timelineId, clipIds: [clipId], actionName: "Add Keyframe", live: false, requestId: requestId) {
            $0.stampKeyframe(for: property, at: frame)
        }
    }

    /// Source aspect over canvas aspect, from the media's size or a nested timeline's.
    private func canvasAspect(of clip: Clip, in timeline: Timeline) -> Double? {
        let size: (Int, Int)? = manifest.entries.first { $0.id == clip.mediaRef }.flatMap { entry in
            entry.sourceWidth.flatMap { w in entry.sourceHeight.map { (w, $0) } }
        } ?? file?.timelines.first { $0.id == clip.mediaRef }.map { ($0.width, $0.height) }
        guard let (w, h) = size, w > 0, h > 0, timeline.width > 0, timeline.height > 0 else { return nil }
        return (Double(w) / Double(h)) / (Double(timeline.width) / Double(timeline.height))
    }

    func timeline(_ id: String) throws -> Timeline {
        guard let file else { throw EngineError(code: "no_project", message: "Open a project first") }
        guard let timeline = file.timelines.first(where: { $0.id == id }) else {
            throw EngineError(code: "timeline_not_found", message: "No timeline \(id)")
        }
        return timeline
    }

    mutating func restore(_ snapshot: (state: EditHistory.Snapshot, timelineId: String, actionName: String)?, requestId: Int) throws -> EngineResponse {
        guard file != nil else { throw EngineError(code: "no_project", message: "Open a project first") }
        guard let snapshot else {
            return EngineResponse(id: requestId, ok: true, changed: false, project: projectSummary(), editState: editState)
        }
        file!.timelines = snapshot.state.timelines
        manifest = snapshot.state.manifest
        activateTimeline(snapshot.timelineId)
        edited = true
        var response = EngineResponse(id: requestId, ok: true, changed: true, project: projectSummary(), editState: editState)
        response.timelineId = snapshot.timelineId
        response.actionName = snapshot.actionName
        return response
    }

    /// Writes project.json and media.json atomically, encoded the way the Mac app saves them.
    private mutating func save() throws {
        guard let file, let projectURL else { throw EngineError(code: "no_project", message: "Open a project first") }
        let files: [(String, () throws -> Data)] = [
            (ProjectPackage.timelineFilename, { try JSONEncoder().encode(file) }),
            (ProjectPackage.manifestFilename, { [manifest] in try JSONEncoder().encode(manifest) }),
        ]
        for (name, encode) in files {
            do {
                try encode().write(to: projectURL.appendingPathComponent(name), options: .atomic)
            } catch {
                throw EngineError(code: "save_failed", message: "Cannot write \(name): \(error.localizedDescription)")
            }
        }
        edited = false
    }

    // MARK: Projects and media

    /// Creates an empty package with one timeline at Core's defaults and opens it. Never overwrites.
    private mutating func newProject(path: String) throws -> ProjectSummary {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        guard url.pathExtension.lowercased() == ProjectPackage.fileExtension else {
            throw EngineError(code: "invalid_request", message: "A project path must end in .\(ProjectPackage.fileExtension)")
        }
        guard !FileManager.default.fileExists(atPath: url.path) else {
            throw EngineError(code: "project_exists", message: "\(url.lastPathComponent) already exists")
        }
        let timeline = Timeline()
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            try JSONEncoder().encode(ProjectFile(timelines: [timeline], activeTimelineId: timeline.id))
                .write(to: url.appendingPathComponent(ProjectPackage.timelineFilename), options: .atomic)
            try JSONEncoder().encode(MediaManifest())
                .write(to: url.appendingPathComponent(ProjectPackage.manifestFilename), options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw EngineError(code: "project_create_failed", message: error.localizedDescription)
        }
        return try open(path: url.path)
    }

    enum LibraryImport {
        enum SkipReason: String { case unsupportedType = "unsupported_type", missing, unreadable }
        case entry(MediaManifestEntry)
        case skipped(SkipReason)
    }

    /// The library entry for a probed file, referencing it where it is, or why it can't be imported.
    static func libraryEntry(for item: ImportItem, projectURL: URL) -> LibraryImport {
        let url = URL(fileURLWithPath: item.path).standardizedFileURL
        // ponytail: Lottie and HTML templates need their own renderers; video, image, audio and subtitles only for now.
        guard let type = ClipType(fileExtension: url.pathExtension.lowercased()), type != .lottie, type != .template else {
            return .skipped(.unsupportedType)
        }
        guard FileManager.default.fileExists(atPath: url.path) else { return .skipped(.missing) }
        let duration: Double
        switch type {
        case .image: duration = Defaults.imageDurationSeconds
        // A subtitle file lasts until its last cue ends, as on the Mac; one that doesn't parse is unreadable.
        case .subtitle: duration = (try? SubtitleFileParser.parse(contentsOf: url))?.map(\.endSeconds).max() ?? 0
        default: duration = item.durationSeconds ?? 0
        }
        guard duration.isFinite, duration > 0 else { return .skipped(.unreadable) }
        let packagePath = projectURL.standardizedFileURL.path
        let source: MediaSource = url.path.hasPrefix(packagePath + "/")
            ? .project(relativePath: String(url.path.dropFirst(packagePath.count + 1)))
            : .external(absolutePath: url.path)
        return .entry(MediaManifestEntry(
            id: UUID().uuidString, name: url.deletingPathExtension().lastPathComponent, type: type, source: source, duration: duration,
            sourceWidth: item.width, sourceHeight: item.height, sourceFPS: item.fps,
            hasAudio: type == .audio ? true : (item.hasAudio ?? false)
        ))
    }

    /// Source-second ranges from `[start, end]` pairs; each must be finite with end after start.
    static func segments(_ raw: [String: [Double]]?) throws -> [String: ClosedRange<Double>] {
        try (raw ?? [:]).mapValues { pair in
            guard pair.count == 2, pair.allSatisfy(\.isFinite), pair[0] >= 0, pair[1] > pair[0] else {
                throw EngineError(code: "invalid_request", message: "A segment is [start, end] in source seconds with end after start")
            }
            return pair[0]...pair[1]
        }
    }

    /// Places media one after another from `frame`, overwriting what is there, as one undoable edit.
    private mutating func addToTimeline(
        timelineId: String, mediaIds: [String], frame: Int, trackIndex: Int?, ripple: Bool,
        segments: [String: ClosedRange<Double>], requestId: Int
    ) throws -> EngineResponse {
        let entries = Dictionary(manifest.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let media = mediaIds.compactMap { entries[$0].map(MediaInfo.init(entry:)) }
        guard media.count == mediaIds.count else {
            throw EngineError(code: "media_not_found", message: "Unknown media id")
        }
        guard !media.contains(where: { $0.type == .subtitle }) else {
            throw EngineError(code: "refused", message: "Subtitle files are placed as captions with addSubtitleCaptions")
        }
        let actionName = media.count > 1 ? "Add Clips" : "Add Clip"
        var placed: [String] = []
        if ripple {
            var next = try timeline(timelineId)
            // As the Mac drops: visual media on the visual track, audio-only media on the audio track, both at `frame`.
            for group in [media.filter { $0.type != .audio }, media.filter { $0.type == .audio }] where !group.isEmpty {
                let specs = group.map { item in
                    let segment = segments[item.id]
                    return RippleInsertSpec(media: item, durationFrames: next.clipDurationFrames(for: item, segment: segment),
                                            trimStartFrame: segment.map { secondsToFrame(seconds: $0.lowerBound, fps: next.fps) })
                }
                let duration = specs.reduce(0) { $0 + $1.durationFrames }
                let index = Self.targetTrack(for: group[0], requested: trackIndex, in: &next, startFrame: frame, duration: duration)
                switch next.rippleInsertClips(specs, trackIndex: index, atFrame: frame,
                                              ripplingMarkers: ripplesMarkers, multicamGroups: file?.multicamGroups ?? []) {
                case .refused(let reason): throw EngineError(code: "refused", message: reason)
                case .inserted(let ids): placed += ids
                }
            }
            var response = try edit(timelineId: timelineId, actionName: actionName, requestId: requestId) { $0 = next }
            response.clipIds = placed
            return response
        }
        var response = try edit(timelineId: timelineId, actionName: actionName, requestId: requestId) { timeline in
            var cursor = frame
            for item in media {
                let segment = segments[item.id]
                let duration = timeline.clipDurationFrames(for: item, segment: segment)
                let index = Self.targetTrack(for: item, requested: trackIndex, in: &timeline, startFrame: cursor, duration: duration)
                timeline.clearRegion(trackIndex: index, start: cursor, end: cursor + duration, pruning: false)
                placed += timeline.placeClip(media: item, trackIndex: index, startFrame: cursor, durationFrames: duration,
                                             sourceSegment: segment)
                cursor += duration
            }
        }
        response.clipIds = placed
        return response
    }

    /// The requested track when it takes the media; otherwise the top visual track or a free audio track, created if needed.
    private static func targetTrack(
        for media: MediaInfo, requested: Int?, in timeline: inout Timeline, startFrame: Int, duration: Int
    ) -> Int {
        let wanted: ClipType = media.type == .audio ? .audio : .video
        if let requested, timeline.tracks.indices.contains(requested), timeline.tracks[requested].type.isCompatible(with: wanted) {
            return requested
        }
        if wanted == .audio {
            return timeline.resolveOrCreateAudioTrack(startFrame: startFrame, duration: duration)
        }
        if let first = timeline.tracks.first, first.type != .audio {
            return 0
        }
        return timeline.insertTrack(Track(type: .video), at: 0)
    }

    func layers(timelineId: String, frame: Int) throws -> FrameLayers {
        let timeline = try timeline(timelineId)
        let entries = Dictionary(manifest.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return Self.layers(of: timeline, entries: entries, projectURL: projectURL, frame: frame, liveClip: liveClip)
    }

    static func layers(
        of timeline: Timeline, entries: [String: MediaManifestEntry], projectURL: URL?, frame: Int, liveClip: (Clip) -> Clip = { $0 }
    ) -> FrameLayers {
        let clips = timeline.visualClips(at: frame).map(liveClip)
        var layers = clips.map { clip -> FrameLayer in
            let mediaType = clip.mediaType.rawValue
            let placement = Self.placement(of: clip, at: frame, in: timeline)
            if clip.mediaType == .text {
                let fillMode = clip.textFillMode ?? .color
                var layer = FrameLayer(clipId: clip.id, mediaType: mediaType, status: .ready, placement: placement)
                layer.text = TextLayer(drawing: clip.textContent ?? "", style: clip.textStyleAt(frame: frame).scaledVisualStyle,
                                       fillMode: fillMode, matteColor: fillMode == .footage ? (clip.textStyle ?? TextStyle()).color : nil)
                return layer
            }
            guard clip.mediaType == .video || clip.mediaType == .image else {
                return FrameLayer(clipId: clip.id, mediaType: mediaType, status: .unsupported, placement: placement)
            }
            guard let url = entries[clip.mediaRef]?.expectedURL(projectURL: projectURL),
                  FileManager.default.fileExists(atPath: url.path) else {
                return FrameLayer(clipId: clip.id, mediaType: mediaType, status: .offline, placement: placement)
            }
            let seconds = clip.mediaType == .image ? 0 : clip.sourceSeconds(atTimelineFrame: frame, fps: timeline.fps)
            return FrameLayer(clipId: clip.id, mediaType: mediaType, status: .ready, path: url.path,
                              sourceSeconds: seconds, placement: placement)
        }
        for (i, clip) in clips.enumerated() where layers[i].status == .ready {
            layers[i].look = clip.look(at: frame)
            layers[i].sourceWidth = entries[clip.mediaRef]?.sourceWidth
            layers[i].sourceHeight = entries[clip.mediaRef]?.sourceHeight
        }
        return FrameLayers(
            timelineId: timeline.id,
            frame: frame,
            timecode: formatTimecode(frame: frame, fps: timeline.fps),
            layers: layers
        )
    }

    private static func summary(of clip: Clip, in timeline: Timeline, entry: MediaManifestEntry?, projectURL: URL) -> ClipSummary {
        let fps = timeline.fps
        let path = entry?.expectedURL(projectURL: projectURL).map(\.path).flatMap {
            FileManager.default.fileExists(atPath: $0) ? $0 : nil
        }
        let aspect: Double? = entry.flatMap { entry in
            guard let w = entry.sourceWidth, let h = entry.sourceHeight, w > 0, h > 0 else { return nil }
            return Double(w) / Double(h)
        }
        return ClipSummary(
            id: clip.id,
            name: clip.mediaType == .text ? (clip.textContent ?? "") : (entry?.name ?? clip.mediaRef),
            mediaType: clip.mediaType.rawValue,
            sourceClipType: clip.sourceClipType.rawValue,
            startFrame: clip.startFrame,
            durationFrames: clip.durationFrames,
            durationLabel: formatClipDuration(frame: clip.durationFrames, fps: fps),
            mediaPath: path,
            sourceAspect: aspect,
            volumeDb: VolumeScale.dbFromLinear(clip.volume),
            linkedClipIds: clip.linkGroupId == nil ? [] : timeline.linkedPartnerIds(of: clip.id),
            mediaRef: clip.mediaRef,
            speed: clip.speed
        )
    }

    func sourceTimes(timelineId: String, clips requested: [ClipFrames]) throws -> [[Double?]] {
        guard let file else { throw EngineError(code: "no_project", message: "Open a project first") }
        guard let timeline = file.timelines.first(where: { $0.id == timelineId }) else {
            throw EngineError(code: "timeline_not_found", message: "No timeline \(timelineId)")
        }
        var clips: [String: Clip] = [:]
        for track in timeline.tracks { for clip in track.clips { clips[clip.id] = clip } }
        return requested.map { item in
            guard let clip = clips[item.clipId] else { return item.frames.map { _ in nil } }
            return item.frames.map { clip.sourceSeconds(atTimelineFrame: $0, fps: timeline.fps) }
        }
    }

    func audioPlan(timelineId: String) throws -> AudioPlan {
        let timeline = try timeline(timelineId)
        let entries = Dictionary(manifest.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return Self.audioPlan(of: timeline, entries: entries, projectURL: projectURL)
    }

    static func audioPlan(of timeline: Timeline, entries: [String: MediaManifestEntry], projectURL: URL?) -> AudioPlan {
        var segments: [AudioSegment] = []
        var skipped: [SkippedAudio] = []
        for track in timeline.tracks where track.mixesAudio {
            for clip in track.audioLane {
                // ponytail: nested and speed-changed audio stay silent until the mixer time-stretches and flattens nests.
                if clip.sourceClipType == .sequence { skipped.append(.init(clipId: clip.id, reason: .nested)); continue }
                if clip.speed != 1 || clip.speedCurve != nil { skipped.append(.init(clipId: clip.id, reason: .speed)); continue }
                guard let url = entries[clip.mediaRef]?.expectedURL(projectURL: projectURL),
                      FileManager.default.fileExists(atPath: url.path),
                      let sourceStart = clip.sourceSeconds(atTimelineFrame: clip.startFrame, fps: timeline.fps) else {
                    skipped.append(.init(clipId: clip.id, reason: .offline)); continue
                }
                // Through the clip's end frame, so a fade out reaches silence as the clip ends.
                let gains = (0...clip.durationFrames).map { Float(clip.volumeAt(frame: clip.startFrame + $0)) }
                let constant = gains.allSatisfy { $0 == gains.first }
                segments.append(AudioSegment(
                    clipId: clip.id, path: url.path, startFrame: clip.startFrame, durationFrames: clip.durationFrames,
                    sourceStartSeconds: sourceStart, gain: constant ? gains.first : nil, gains: constant ? nil : gains
                ))
            }
        }
        return AudioPlan(timelineId: timeline.id, fps: timeline.fps, segments: segments, skipped: skipped)
    }

    private static func placement(of clip: Clip, at frame: Int, in timeline: Timeline) -> Placement {
        let transform = clip.transformAt(frame: frame)
        let topLeft = transform.topLeft
        var tiltCorners: [Double]?
        if clip.mediaType == .text, transform.hasTiltRotation, timeline.width > 0, timeline.height > 0 {
            let w = Double(timeline.width), h = Double(timeline.height)
            let corners = TextTiltGeometry.corners(
                of: CGRect(origin: CGPoint(x: 0, y: 0), size: CGSize(width: w, height: h)),
                around: CGPoint(x: transform.centerX * w, y: transform.centerY * h),
                transform: transform,
                canvasSize: CGSize(width: w, height: h)
            )
            tiltCorners = corners.points.flatMap { [Double($0.x) / w, Double($0.y) / h] }
        }
        return Placement(
            x: topLeft.x,
            y: topLeft.y,
            width: transform.width,
            height: transform.height,
            rotationDegrees: transform.rotation,
            flipHorizontal: transform.flipHorizontal,
            flipVertical: transform.flipVertical,
            opacity: min(1, max(0, clip.opacityAt(frame: frame))),
            tiltCorners: tiltCorners
        )
    }
}

/// A clip's uncommitted state while an inspector control drags; ignored once the committed clip changes.
struct LiveClip {
    var base: Clip
    var live: Clip
}
