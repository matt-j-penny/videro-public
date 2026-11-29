import Foundation

/// add_clips and insert_clips: place library media or nested timelines on the active timeline.
public enum PlacementTools {
    private struct AddClipsInput: DecodableToolArgs {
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

    private struct InsertClipsInput: DecodableToolArgs {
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

    private struct AddClipSpec {
        let media: MediaInfo
        var trackId: String?
        let startFrame: Int
        let durationFrames: Int
        let trimStartFrame: Int?
        let trimEndFrame: Int?
    }

    private static let maximumSourceSeconds = 1e9

    /// Library media, or a nested timeline standing in as `.sequence` media.
    public static func clipSource(_ id: String, in project: AgentProjectState, path: String) throws -> MediaInfo {
        if let media = project.mediaInfo(for: id) {
            guard media.type != .subtitle else {
                throw ToolError("\(path): '\(id)' is a subtitle file and can't be placed as a clip. Use add_captions with subtitleMediaRef to place its cues as captions.")
            }
            return media
        }
        guard let child = project.timeline(for: id) else {
            throw ToolError("\(path): media asset or timeline not found: \(id)")
        }
        if let reason = project.timeline.nestRefusal(for: child, resolve: project.timeline(for:)) {
            throw ToolError("\(path): \(reason)")
        }
        return MediaInfo(
            id: child.id, type: .sequence,
            durationSeconds: Double(child.totalFrames) / Double(project.timeline.fps),
            hasAudio: child.hasAudioClips, sourceWidth: child.width, sourceHeight: child.height
        )
    }

    /// Matches the canvas to the first placed video, never its fps: the settings to apply first and what to tell the agent.
    public static func canvasSync(for media: [MediaInfo], in project: AgentProjectState) -> (settings: TimelineSettings?, note: String?) {
        let timeline = project.timeline
        var settings: TimelineSettings?
        var notes: [String] = []
        switch SettingsAdoption.forPlacing(media, on: timeline, timelines: project.timelines, adoptFPS: false) {
        case .keep:
            break
        case .configure(let adopted):
            settings = adopted
            if adopted.width != timeline.width || adopted.height != timeline.height {
                notes.append("Set timeline to \(adopted.width)×\(adopted.height) to match clip.")
            }
        case .mismatch(let adopted):
            settings = TimelineSettings(fps: timeline.fps, width: adopted.width, height: adopted.height)
            notes.append("Matched timeline resolution to clip: \(adopted.width)×\(adopted.height).")
        }
        if let clipFPS = media.first(where: { $0.type == .video })?.roundedFPS, clipFPS != timeline.fps {
            notes.append("Clip is \(clipFPS)fps but project is \(timeline.fps)fps; clips placed at \(timeline.fps)fps and frame counts are interpreted at \(timeline.fps)fps. To conform, call set_project_settings then re-read get_timeline.")
        }
        return (settings, notes.isEmpty ? nil : notes.joined(separator: " "))
    }

    /// The active timeline as it reads once `settings` are applied.
    private static func activeTimeline(_ project: AgentProjectState, applying settings: TimelineSettings?) -> Timeline {
        guard let settings else { return project.timeline }
        var timelines = [project.timeline]
        timelines.applySettings(settings, activeTimelineId: project.timeline.id, sourceDimensions: project.sourceDimensions(of:))
        return timelines[0]
    }

    /// Resolves (trimStart, duration, trimEnd). `source` picks a span of the media (unbounded for stills);
    /// an exact frame count pins the timeline length.
    private static func resolvePlacement(
        _ media: MediaInfo, fps: Int,
        durationFrames: Int?, source: [Double]?, path: String, framesLabel: String = "durationFrames"
    ) throws -> (trimStart: Int, duration: Int, trimEnd: Int?) {
        guard durationFrames == nil || source == nil else {
            throw ToolError("\(path): set source OR \(framesLabel), not both — source picks a span of the asset, \(framesLabel) an exact timeline length.")
        }
        let isStill = media.type == .image
        let sourceLen = secondsToFrame(seconds: media.durationSeconds, fps: fps)

        if let source {
            guard source.count == 2 else {
                throw ToolError("\(path): source must be [startSeconds, endSeconds] (got \(source.count) element\(source.count == 1 ? "" : "s"))")
            }
            guard source.allSatisfy({ $0.isFinite && abs($0) <= maximumSourceSeconds }) else {
                throw ToolError("\(path): source seconds must be finite and within \(Int(maximumSourceSeconds)).")
            }
            guard media.durationSeconds > 0 || isStill else {
                throw ToolError("\(path): source needs a known source length; this asset has none. Use \(framesLabel).")
            }
            let start = max(source[0], 0)
            let end = isStill ? source[1] : min(source[1], media.durationSeconds)
            guard end > start else {
                throw ToolError("\(path): source end (\(source[1])) must be greater than start (\(source[0]))\(isStill ? "" : "; source is \(media.durationSeconds)s").")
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

    private static func validateEntryKeys(_ args: [String: Any], allowed: Set<String>) throws {
        guard let raws = args["entries"] as? [Any] else { return }
        for (idx, raw) in raws.enumerated() {
            if let entry = raw as? [String: Any] {
                try validateUnknownKeys(entry, allowed: allowed, path: "entries[\(idx)]")
            }
        }
    }

    public static func addClips(_ project: AgentProjectState, _ args: [String: Any]) throws -> AgentEdit {
        let timeline = project.timeline
        let input: AddClipsInput = try decodeToolArgs(args, path: "add_clips")
        guard !input.entries.isEmpty else { throw ToolError("Missing or empty 'entries' array") }
        try validateEntryKeys(args, allowed: AddClipsInput.Entry.allowedKeys)

        var prepared: [(entry: AddClipsInput.Entry, media: MediaInfo, trackId: String?)] = []
        for (idx, entry) in input.entries.enumerated() {
            let media = try clipSource(entry.mediaRef, in: project, path: "entries[\(idx)]")
            var trackId: String?
            if let ti = entry.trackIndex {
                guard timeline.tracks.indices.contains(ti) else {
                    throw ToolError("entries[\(idx)]: track index \(ti) out of range (0..\(timeline.tracks.count - 1))")
                }
                let targetType = timeline.tracks[ti].type
                guard media.type.isCompatible(with: targetType) else {
                    throw ToolError("entries[\(idx)]: asset type \(media.type.rawValue) is not compatible with \(targetType.rawValue) track at index \(ti)")
                }
                trackId = timeline.tracks[ti].id
            }
            guard entry.startFrame >= 0 else {
                throw ToolError("entries[\(idx)]: startFrame must be >= 0 (got \(entry.startFrame))")
            }
            prepared.append((entry, media, trackId))
        }

        // All-or-none for trackIndex: a new track at index 0 would shift any explicit indices.
        let omittedCount = prepared.filter { $0.trackId == nil }.count
        guard omittedCount == 0 || omittedCount == prepared.count else {
            throw ToolError("Mixed trackIndex: \(omittedCount) of \(prepared.count) entries omitted trackIndex. Either set it on every entry or omit it on every entry (to auto-create shared tracks).")
        }

        var specs: [AddClipSpec] = []
        for (idx, p) in prepared.enumerated() {
            if let end = p.entry.endFrame, end <= p.entry.startFrame {
                throw ToolError("entries[\(idx)]: endFrame (\(end)) must be greater than startFrame (\(p.entry.startFrame))")
            }
            let place = try resolvePlacement(p.media, fps: timeline.fps,
                                             durationFrames: p.entry.endFrame.map { $0 - p.entry.startFrame },
                                             source: p.entry.source, path: "entries[\(idx)]", framesLabel: "endFrame")
            specs.append(AddClipSpec(media: p.media, trackId: p.trackId, startFrame: p.entry.startFrame,
                                     durationFrames: place.duration, trimStartFrame: place.trimStart, trimEndFrame: place.trimEnd))
        }

        let sync = canvasSync(for: prepared.map(\.media), in: project)
        var next = activeTimeline(project, applying: sync.settings)
        if omittedCount == specs.count {
            let videoTrackId = specs.contains { $0.media.type != .audio }
                ? next.tracks[next.insertTrack(Track(type: .video), at: 0)].id : nil
            let audioTrackId = specs.contains { $0.media.type == .audio }
                ? next.tracks[next.insertTrack(Track(type: .audio), at: next.tracks.count)].id : nil
            for i in specs.indices {
                specs[i].trackId = specs[i].media.type == .audio ? audioTrackId : videoTrackId
            }
        }

        let nonEmptyBefore = Set(next.tracks.filter { !$0.clips.isEmpty }.map(\.id))
        let orderedIndices = specs.indices.sorted {
            let aAudio = specs[$0].media.type == .audio ? 0 : 1
            let bAudio = specs[$1].media.type == .audio ? 0 : 1
            if aAudio != bAudio { return aAudio < bAudio }
            return (specs[$0].trackId!, specs[$0].startFrame) < (specs[$1].trackId!, specs[$1].startFrame)
        }
        for i in orderedIndices {
            let spec = specs[i]
            guard let trackIdx = next.tracks.firstIndex(where: { $0.id == spec.trackId }) else {
                throw ToolError("entries[\(i)]: destination track no longer exists")
            }
            next.clearRegion(trackIndex: trackIdx, start: spec.startFrame, end: spec.startFrame + spec.durationFrames, pruning: false)
            let ids = next.placeClip(
                media: spec.media, trackIndex: trackIdx,
                startFrame: spec.startFrame, durationFrames: spec.durationFrames,
                trimStartFrame: spec.trimStartFrame, trimEndFrame: spec.trimEndFrame
            )
            guard !ids.isEmpty else {
                throw ToolError("entries[\(i)]: failed to place clip on track \(trackIdx) at frame \(spec.startFrame)")
            }
        }
        next.removeTracks(ids: Set(next.tracks.filter { $0.clips.isEmpty && nonEmptyBefore.contains($0.id) }.map(\.id)))

        return AgentEdit(
            actionName: specs.count == 1 ? "Add Clip (Agent)" : "Add Clips (Agent)",
            settings: sync.settings,
            timeline: next,
            notes: sync.note.map { [$0] } ?? []
        )
    }

    public static func insertClips(_ project: AgentProjectState, _ args: [String: Any]) throws -> AgentEdit {
        let timeline = project.timeline
        let input: InsertClipsInput = try decodeToolArgs(args, path: "insert_clips")
        guard !input.entries.isEmpty else { throw ToolError("Missing or empty 'entries' array") }
        try validateEntryKeys(args, allowed: InsertClipsInput.Entry.allowedKeys)
        guard timeline.tracks.indices.contains(input.trackIndex) else {
            throw ToolError("trackIndex \(input.trackIndex) out of range (0..\(timeline.tracks.count - 1))")
        }
        guard input.atFrame >= 0 else { throw ToolError("atFrame must be >= 0 (got \(input.atFrame))") }
        let targetType = timeline.tracks[input.trackIndex].type

        var media: [MediaInfo] = []
        for (idx, entry) in input.entries.enumerated() {
            let source = try clipSource(entry.mediaRef, in: project, path: "entries[\(idx)]")
            guard source.type.isCompatible(with: targetType) else {
                throw ToolError("entries[\(idx)]: asset type \(source.type.rawValue) is not compatible with \(targetType.rawValue) track at index \(input.trackIndex)")
            }
            media.append(source)
        }

        var specs: [RippleInsertSpec] = []
        for (idx, entry) in input.entries.enumerated() {
            let place = try resolvePlacement(media[idx], fps: timeline.fps,
                                             durationFrames: entry.durationFrames,
                                             source: entry.source, path: "entries[\(idx)]")
            specs.append(RippleInsertSpec(media: media[idx], durationFrames: place.duration,
                                          trimStartFrame: place.trimStart, trimEndFrame: place.trimEnd))
        }

        let sync = canvasSync(for: media, in: project)
        var next = activeTimeline(project, applying: sync.settings)
        let failure = "Insert failed on track \(input.trackIndex) at frame \(input.atFrame)"
        switch next.rippleInsertClips(specs, trackIndex: input.trackIndex, atFrame: input.atFrame,
                                      ripplingMarkers: project.ripplesMarkers, multicamGroups: project.multicamGroups) {
        case .refused(let reason):
            throw ToolError(failure, notice: reason)
        case .inserted(let ids):
            guard !ids.isEmpty else { throw ToolError(failure) }
        }
        return AgentEdit(
            actionName: specs.count == 1 ? "Insert Clip (Agent)" : "Insert Clips (Agent)",
            settings: sync.settings,
            timeline: next,
            notes: sync.note.map { [$0] } ?? []
        )
    }
}
