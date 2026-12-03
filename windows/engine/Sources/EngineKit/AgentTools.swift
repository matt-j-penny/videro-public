import Foundation
import VideroCore

/// Runs the agent tools VideroCore shares with the Mac against the open project.
extension Engine {
    mutating func callTool(
        _ name: String,
        argumentsJSON: String,
        timelineId: String,
        frame: Int,
        transcriptDirectory: URL,
        skillDirectories: [URL],
        requestId: Int
    ) throws -> EngineResponse {
        guard let file else { throw EngineError(code: "no_project", message: "Open a project first") }
        guard let timeline = file.timelines.first(where: { $0.id == timelineId }) else {
            throw EngineError(code: "timeline_not_found", message: "No timeline \(timelineId)")
        }
        guard let tool = ToolName(rawValue: name), SharedToolDefinitions.all.contains(where: { $0.name == tool }) else {
            return reply(requestId, .error("Unknown tool: \(name)"))
        }
        guard let arguments = (try? JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8))) as? [String: Any] else {
            return reply(requestId, .error("\(name): arguments must be a JSON object."))
        }
        let project = projectState(timeline, frame: frame)
        let idsBefore = AgentIds.universe(project)
        var response: EngineResponse
        do {
            let args = try AgentIds.expandingPrefixes(in: arguments.filter { !($0.value is NSNull) && ($0.value as? String) != "" }, universe: idsBefore)
            response = try run(tool, args, project: project, transcriptDirectory: transcriptDirectory, skillDirectories: skillDirectories, requestId: requestId)
        } catch let error as ToolError {
            response = reply(requestId, .error(error.message))
        }
        guard let reply = response.toolResult else { return response }
        let universe = idsBefore.union(AgentIds.universe(projectState(self.file!.timelines.first { $0.id == timelineId } ?? timeline, frame: frame)))
        let shortened = AgentIds.shortening(reply.isError ? .error(reply.text) : .ok(reply.text), universe: universe)
        if case .text(let text) = shortened.content.first { response.toolResult?.text = text }
        return response
    }

    func projectState(_ timeline: Timeline, frame: Int) -> AgentProjectState {
        AgentProjectState(
            timeline: timeline,
            timelines: file?.timelines ?? [timeline],
            currentFrame: frame,
            multicamGroups: file?.multicamGroups ?? [],
            media: manifest.entries.map(MediaInfo.init(entry:)),
            manifest: manifest,
            ripplesMarkers: ripplesMarkers
        )
    }

    private func reply(_ requestId: Int, _ result: ToolResult, changed: Bool = false) -> EngineResponse {
        let text = result.content.compactMap { block -> String? in
            if case .text(let text) = block { return text }
            return nil
        }.joined(separator: "\n")
        var response = EngineResponse(id: requestId, ok: true, changed: changed, editState: editState)
        response.toolResult = AgentToolReply(text: text, isError: result.isError)
        return response
    }

    private mutating func run(
        _ tool: ToolName,
        _ args: [String: Any],
        project: AgentProjectState,
        transcriptDirectory: URL,
        skillDirectories: [URL],
        requestId: Int
    ) throws -> EngineResponse {
        switch tool {
        case .readSkill:
            let skills = SkillTools.scan(skillDirectories)
            let bodies = Dictionary(uniqueKeysWithValues: skills.map { ($0.skill.id, $0.body) })
            return reply(requestId, .ok(try SkillTools.readSkill(args, skills: skills.map(\.skill), body: { bodies[$0] })))
        case .getTimeline:
            return reply(requestId, .ok(try TimelineReading.getTimeline(project, args)))
        case .getMedia:
            return reply(requestId, .ok(try MediaTools.getMedia(project, args)))
        case .splitClips:
            return try commit(try ClipTools.splitClips(project, args), project: project, requestId: requestId)
        case .removeClips:
            return try commit(try ClipTools.removeClips(project, args), project: project, requestId: requestId)
        case .moveClips:
            return try commit(try ClipTools.moveClips(project, args), project: project, requestId: requestId)
        case .rippleDeleteRanges:
            return try commit(try ClipTools.rippleDeleteRanges(project, args), project: project, requestId: requestId)
        case .setClipProperties:
            return try commit(try ClipPropertyTools.setClipProperties(project, args), project: project, requestId: requestId)
        case .setKeyframes:
            return try commit(try ClipPropertyTools.setKeyframes(project, args), project: project, requestId: requestId)
        case .addClips:
            return try commit(try PlacementTools.addClips(project, args), project: project, requestId: requestId)
        case .insertClips:
            return try commit(try PlacementTools.insertClips(project, args), project: project, requestId: requestId)
        case .manageTracks:
            return try commit(try TrackTools.manageTracks(project, args), project: project, requestId: requestId)
        case .setProjectSettings:
            let change = try ProjectSettingsTools.setProjectSettings(project, args)
            var response = try editProject(timelineId: project.timeline.id, actionName: change.actionName, requestId: requestId) {
                $0.applySettings(change.settings, activeTimelineId: project.timeline.id, sourceDimensions: project.sourceDimensions(of:))
            }
            response.toolResult = AgentToolReply(text: change.reply, isError: false)
            return response
        case .manageMarkers:
            let change = try MarkerTools.change(project, args)
            var receipt: TimelineMarkerChangeReceipt?
            var response: EngineResponse
            do {
                response = try changeMarkers(timelineId: project.timeline.id, actionName: change.actionName, requestId: requestId,
                                             creates: change.creates, updates: change.updates, deleteIds: change.deleteIds) {
                    receipt = $0
                }
            } catch let error as TimelineMarkerValidationError {
                throw MarkerTools.refusal(error)
            }
            response.toolResult = AgentToolReply(text: MarkerTools.reply(receipt!), isError: false)
            return response
        case .undo:
            guard let entry = history.undo() else { throw ToolError("Nothing to undo.") }
            var response = try restore((entry.before, entry.timelineId, entry.actionName), requestId: requestId)
            response.toolResult = AgentToolReply(
                text: "Undid the latest action. The timeline is restored to its state before that edit; re-read with get_timeline or get_transcript before editing again.",
                isError: false
            )
            return response
        case .getTranscript:
            if let language = args.string("language") { throw ToolError("get_transcript: language '\(language)' can't be forced here; transcription detects it.") }
            let session = try TranscriptTools.getTranscriptSession(project, args, language: nil)
            let transcripts = try cachedTranscripts(for: session, project: project, directory: transcriptDirectory)
            switch transcripts {
            case .missing(let jobs): return transcriptsRequired(jobs, requestId: requestId)
            case .found(let set):
                let json = try TranscriptTools.getTranscript(project, args, session: session, transcripts: set)
                lastTranscriptSession = session
                return reply(requestId, .ok(json))
            }
        case .addTexts:
            return try commit(try TextTools.addTexts(project, args, measure: measurer(requestId)), project: project, requestId: requestId)
        case .updateText:
            return try commit(try TextTools.updateText(project, args, measure: measurer(requestId)), project: project, requestId: requestId)
        case .addCaptions:
            let request = try CaptionTools.request(project, args)
            guard let scope = request.scope else {
                throw ToolError("add_captions: subtitle files can't be placed as captions in Videro for Windows yet. Omit subtitleMediaRef to caption spoken audio.")
            }
            if let language = request.language { throw ToolError("add_captions: language '\(language)' can't be forced here; transcription detects it.") }
            if request.censorProfanity { throw ToolError("add_captions: censorProfanity isn't available here; on-device transcription can't mask profanity yet.") }
            let session = TranscriptSession(language: nil, scope: scope, project: project)
            switch try cachedTranscripts(for: session, project: project, directory: transcriptDirectory) {
            case .missing(let jobs): return transcriptsRequired(jobs, requestId: requestId)
            case .found(let set):
                let measure = measurer(requestId)
                let specs = try CaptionSpecBuilder.build(try CaptionTools.specInput(project, request, transcripts: set), measure: measure)
                return try commit(try CaptionTools.captionEdit(project, request, specs: specs, measure: measure), project: project, requestId: requestId)
            }
        case .removeWords:
            let request = try TranscriptTools.removeWordsRequest(args)
            let session = try TranscriptTools.removeWordsSession(project, request, remembered: lastTranscriptSession, language: nil)
            switch try cachedTranscripts(for: session, project: project, directory: transcriptDirectory) {
            case .missing(let jobs): return transcriptsRequired(jobs, requestId: requestId)
            case .found(let set):
                let transcript = TranscriptTools.timelineTranscript(project, session: session, transcripts: set)
                var loudness: [String: (start: Int, frames: [Float])] = [:]
                for clipId in try TranscriptTools.removeWordsClipIds(request, transcript: transcript) {
                    guard let location = project.timeline.location(ofClip: clipId) else { continue }
                    let clip = project.timeline.tracks[location.trackIndex].clips[location.clipIndex]
                    loudness[clipId] = try clipLoudness(clip, fps: project.timeline.fps, requestId: requestId)
                }
                return try commit(try TranscriptTools.removeWords(project, request, transcript: transcript, loudness: loudness), project: project, requestId: requestId)
            }
        case .importMedia:
            return try importMedia(try ImportTools.request(args), requestId: requestId)
        case .removeSilence:
            return try commit(try removeSilence(project, args, requestId: requestId), project: project, requestId: requestId)
        case .checkCuts:
            return reply(requestId, .ok(try checkCuts(project, args, requestId: requestId)))
        case .tightenCuts:
            switch try tightenCuts(project, args, requestId: requestId) {
            case .unchanged(let receipt): return reply(requestId, .ok(receipt))
            case .edited(let edit): return try commit(edit, project: project, requestId: requestId)
            }
        case .createTimeline:
            let creation = try TimelineTools.createTimeline(project, args)
            // Recorded on the timeline in front, so undo brings it back to the front.
            _ = try editProject(timelineId: project.timeline.id, actionName: creation.actionName, requestId: requestId) {
                $0.append(creation.timeline)
            }
            if let source = creation.sourceTimelineId, let state = file?.viewStates?[source] {
                file!.viewStates![creation.timeline.id] = state
            }
            return switchedTo(creation.timeline.id, reply: creation.reply, changed: true, requestId: requestId)
        case .setActiveTimeline:
            let target = try TimelineTools.setActiveTimeline(project, args)
            return switchedTo(target.timelineId, reply: target.reply, changed: false, requestId: requestId)
        case .manageClipLinks:
            return try commit(try LinkTools.manageClipLinks(project, args), project: project, requestId: requestId)
        case .swapClipMedia:
            return try commit(try ClipSourceTools.swapClipMedia(project, args), project: project, requestId: requestId)
        case .copyClipSettings:
            return try commit(try ClipSourceTools.copyClipSettings(project, args, measure: measurer(requestId)), project: project, requestId: requestId)
        case .applyLayout:
            return try commit(try LayoutTools.applyLayout(project, args), project: project, requestId: requestId)
        case .setSpeedRamp:
            return try commit(try SpeedRampTools.setSpeedRamp(project, args), project: project, requestId: requestId)
        case .applyColor:
            let projectId = lutProjectId
            return try commit(try ColorTools.applyColor(project, args) { path in
                do { return try LUTStore.store(path: path, projectId: projectId, supportDirectory: LUTStore.defaultSupportDirectory) }
                catch let error as LUTStoreError { throw ToolError(error.errorDescription ?? "Invalid LUT.") }
            }, project: project, requestId: requestId)
        case .applyEffect:
            return try commit(try ColorTools.applyEffect(project, args), project: project, requestId: requestId)
        case .setMasks:
            return try commit(try ColorTools.setMasks(project, args), project: project, requestId: requestId)
        case .inspectColor:
            let result = try inspectColor(project, args, requestId: requestId)
            var response = reply(requestId, .ok(result.text))
            response.toolResult?.images = result.images
            return response
        case .exportProject:
            return reply(requestId, .ok(try exportProject(project, args, requestId: requestId)))
        case .manageExports:
            return reply(requestId, .ok(try manageExports(args, requestId: requestId)))
        default:
            return reply(requestId, .error("Unknown tool: \(tool.rawValue)"))
        }
    }

    /// Brings timeline `id` to the front and names it in the response, so the editor and the next tool call follow.
    private mutating func switchedTo(_ id: String, reply text: String, changed: Bool, requestId: Int) -> EngineResponse {
        activateTimeline(id)
        var response = EngineResponse(id: requestId, ok: true, changed: changed, project: projectSummary(), editState: editState)
        response.timelineId = id
        response.toolResult = AgentToolReply(text: text, isError: false)
        return response
    }

    /// Text measurement by the host app, which owns the fonts its preview draws with.
    func measurer(_ requestId: Int) -> TextMeasurer {
        { [host] in try host.measureText($0, requestId: requestId) }
    }

    /// Records the edit as one undoable action and reports what changed in get_timeline shapes.
    private mutating func commit(_ edit: AgentEdit, project: AgentProjectState, requestId: Int) throws -> EngineResponse {
        let snapshot = MutationReceipt.snapshot(project.timeline)
        let receipt = MutationReceipt.json(edit.timeline, since: snapshot, touched: edit.touched, extra: edit.extra, notes: edit.notes)
        guard let index = file?.timelines.firstIndex(where: { $0.id == edit.timeline.id }) else {
            throw EngineError(code: "timeline_not_found", message: "No timeline \(edit.timeline.id)")
        }
        var response = try editProject(timelineId: project.timeline.id, actionName: edit.actionName, requestId: requestId) { timelines in
            if let settings = edit.settings {
                timelines.applySettings(settings, activeTimelineId: project.timeline.id, sourceDimensions: project.sourceDimensions(of:))
            }
            timelines[index] = edit.timeline
        }
        response.toolResult = AgentToolReply(text: receipt, isError: false)
        return response
    }

    enum CachedTranscripts {
        case found(TranscriptSet)
        case missing([TranscriptJob])
    }

    /// Transcripts from the cache, or the files still to transcribe when any are missing.
    func cachedTranscripts(
        for session: TranscriptSession,
        project: AgentProjectState,
        directory: URL
    ) throws -> CachedTranscripts {
        let entries = Dictionary(manifest.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var set = TranscriptSet(results: [:], skipped: [])
        var needed: [TranscriptJob] = []
        for ref in session.mediaRefs(in: project) {
            guard let entry = entries[ref],
                  let url = projectURL.flatMap({ entry.expectedURL(projectURL: $0) }),
                  FileManager.default.fileExists(atPath: url.path) else {
                set.skipped.append(["file": entries[ref]?.name ?? ref, "reason": "The media file is offline."])
                continue
            }
            let cacheURL = try TranscriptCacheKey.url(for: url, in: directory)
            if let data = FileManager.default.contents(atPath: cacheURL.path) {
                do {
                    set.results[ref] = try JSONDecoder().decode(TranscriptionResult.self, from: data)
                } catch {
                    set.skipped.append(["file": url.lastPathComponent, "reason": "The cached transcript is unreadable."])
                }
            } else {
                needed.append(TranscriptJob(mediaRef: ref, path: url.path, outPath: cacheURL.path))
            }
        }
        return needed.isEmpty ? .found(set) : .missing(needed)
    }

    private func transcriptsRequired(_ jobs: [TranscriptJob], requestId: Int) -> EngineResponse {
        var response = EngineResponse.failure(requestId, EngineError(code: "transcripts_required", message: "Transcribe \(jobs.count) file(s), then call again"))
        response.transcriptsNeeded = jobs
        return response
    }
}

/// Names a media file's cached transcript by its path, size and modification time, so edits to the file invalidate it.
enum TranscriptCacheKey {
    static func url(for media: URL, in directory: URL) throws -> URL {
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: media.path)
        } catch {
            throw ToolError("Can't read \(media.lastPathComponent) to transcribe it.")
        }
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return directory.appendingPathComponent("\(fnv1a("\(media.path)|\(modified)|\(size)")).json")
    }

    static func fnv1a(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100_0000_01b3
        }
        return String(hash, radix: 16)
    }
}
