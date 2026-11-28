import Foundation
import VideroCore

/// One open `.videro` project. All timing and edit rules come from VideroCore.
public struct Engine {
    private var projectURL: URL?
    private var file: ProjectFile?
    private var manifest = MediaManifest()
    private var history = EditHistory()
    private var edited = false

    public init() {}

    public mutating func handle(line: String) -> EngineResponse {
        let request: EngineRequest
        do {
            request = try JSONDecoder().decode(EngineRequest.self, from: Data(line.utf8))
        } catch {
            return .failure(nil, EngineError(code: "invalid_request", message: "Request is not valid JSON for the engine protocol"))
        }
        do {
            switch request.command {
            case "open":
                guard let path = request.path, !path.isEmpty else {
                    throw EngineError(code: "invalid_request", message: "open requires path")
                }
                return EngineResponse(id: request.id, ok: true, project: try open(path: path))
            case "frame":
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
            case "undo":
                return try restore(history.undo().map { ($0.before, $0.actionName) }, requestId: request.id)
            case "redo":
                return try restore(history.redo().map { ($0.after, $0.actionName) }, requestId: request.id)
            case "save":
                try save()
                return EngineResponse(id: request.id, ok: true, editState: editState)
            case "timecodes":
                guard let fps = request.fps, fps > 0, let frames = request.frames, frames.count <= 10_000 else {
                    throw EngineError(code: "invalid_request", message: "timecodes requires fps > 0 and at most 10000 frames")
                }
                return EngineResponse(id: request.id, ok: true, timecodes: frames.map { formatTimecode(frame: $0, fps: fps) })
            default:
                throw EngineError(code: "unknown_command", message: "Unknown command \(request.command)")
            }
        } catch let error as EngineError {
            return .failure(request.id, error)
        } catch {
            return .failure(request.id, EngineError(code: "internal", message: String(describing: error)))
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
        self.edited = false
        return projectSummary()
    }

    private var editState: EditState {
        EditState(edited: edited, undoActionName: history.undoActionName, redoActionName: history.redoActionName)
    }

    private func projectSummary() -> ProjectSummary {
        let file = file!, url = projectURL!
        let entries = Dictionary(manifest.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let active = file.activeTimelineId.flatMap { id in file.timelines.first { $0.id == id } } ?? file.timelines[0]
        return ProjectSummary(
            path: url.path,
            activeTimelineId: active.id,
            timelines: file.timelines.map { timeline in
                TimelineSummary(
                    id: timeline.id,
                    name: timeline.name,
                    fps: timeline.fps,
                    width: timeline.width,
                    height: timeline.height,
                    durationFrames: timeline.displayFrames,
                    durationTimecode: formatTimecode(frame: timeline.displayFrames, fps: timeline.fps),
                    outputColorSpace: timeline.outputColorSpace.displayName,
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
                                Self.summary(of: clip, in: timeline, entry: entries[clip.mediaRef], projectURL: url)
                            }
                        )
                    }
                )
            },
            editState: editState
        )
    }

    // MARK: Editing

    private mutating func edit(
        timelineId: String,
        actionName: String,
        requestId: Int,
        _ change: (inout Timeline) -> Void
    ) throws -> EngineResponse {
        guard file != nil else { throw EngineError(code: "no_project", message: "Open a project first") }
        guard let index = file!.timelines.firstIndex(where: { $0.id == timelineId }) else {
            throw EngineError(code: "timeline_not_found", message: "No timeline \(timelineId)")
        }
        let before = file!.timelines[index]
        change(&file!.timelines[index])
        let changed = history.record(actionName, before: before, after: file!.timelines[index])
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

    private mutating func restore(_ snapshot: (timeline: Timeline, actionName: String)?, requestId: Int) throws -> EngineResponse {
        guard file != nil else { throw EngineError(code: "no_project", message: "Open a project first") }
        guard let snapshot, let index = file!.timelines.firstIndex(where: { $0.id == snapshot.timeline.id }) else {
            return EngineResponse(id: requestId, ok: true, changed: false, project: projectSummary(), editState: editState)
        }
        file!.timelines[index] = snapshot.timeline
        edited = true
        var response = EngineResponse(id: requestId, ok: true, changed: true, project: projectSummary(), editState: editState)
        response.timelineId = snapshot.timeline.id
        response.actionName = snapshot.actionName
        return response
    }

    /// Writes project.json atomically, encoded the way the Mac app saves it.
    private mutating func save() throws {
        guard let file, let projectURL else { throw EngineError(code: "no_project", message: "Open a project first") }
        let destination = projectURL.appendingPathComponent(ProjectPackage.timelineFilename)
        do {
            try JSONEncoder().encode(file).write(to: destination, options: .atomic)
        } catch {
            throw EngineError(code: "save_failed", message: "Cannot write \(ProjectPackage.timelineFilename): \(error.localizedDescription)")
        }
        edited = false
    }

    func layers(timelineId: String, frame: Int) throws -> FrameLayers {
        guard let file else { throw EngineError(code: "no_project", message: "Open a project first") }
        guard let timeline = file.timelines.first(where: { $0.id == timelineId }) else {
            throw EngineError(code: "timeline_not_found", message: "No timeline \(timelineId)")
        }
        let entries = Dictionary(manifest.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let layers = timeline.visualClips(at: frame).map { clip -> FrameLayer in
            let mediaType = clip.mediaType.rawValue
            let placement = Self.placement(of: clip, at: frame)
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
        return FrameLayers(
            timelineId: timelineId,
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
            linkedClipIds: clip.linkGroupId == nil ? [] : timeline.linkedPartnerIds(of: clip.id)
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

    private static func placement(of clip: Clip, at frame: Int) -> Placement {
        let transform = clip.transformAt(frame: frame)
        let topLeft = transform.topLeft
        return Placement(
            x: topLeft.x,
            y: topLeft.y,
            width: transform.width,
            height: transform.height,
            rotationDegrees: transform.rotation,
            flipHorizontal: transform.flipHorizontal,
            flipVertical: transform.flipVertical,
            opacity: min(1, max(0, clip.opacityAt(frame: frame)))
        )
    }
}
