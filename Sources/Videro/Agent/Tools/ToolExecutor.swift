import CoreFoundation
import Foundation

/// Shared by the MCP server and the in-app agent.
/// Tool implementations live in the `ToolExecutor+*.swift` extension files.
@MainActor
final class ToolExecutor {
    // In-app chat stays with the editor owned by its project window.
    private weak var inAppEditor: EditorViewModel?
    // External MCP observes the frontmost project only to report what the user sees.
    private let frontmostProjectProvider: (() -> VideoProject?)?
    // External MCP stays on this project until manage_project rebinds it.
    private weak var boundProject: VideoProject?
    // Once resolved, a closed project is never replaced by whichever project is open.
    private(set) var hasResolvedProject = false
    // A timeline switch in the editor must not redirect this session's edits.
    var sessionTimelineId: String?
    private var mcpClientInfo: MCPClientInfo?
    private(set) var mcpSessionActivation = Analytics.SessionActivation()
    private let analyticsSessionID = UUID().uuidString
    let exportQueue: ExportQueue
    let skillStore: SkillStore
    let visualSearchModel: any VisualSearchModelLoading

    var editor: EditorViewModel? {
        frontmostProjectProvider == nil ? inAppEditor : sessionProject?.editorViewModel
    }

    var sessionProject: VideoProject? {
        guard frontmostProjectProvider != nil,
              let project = boundProject,
              AppState.shared.openProjects.contains(where: { $0 === project }) else { return nil }
        return project
    }

    var frontmostProject: VideoProject? { frontmostProjectProvider?() }

    var isExternalSession: Bool { frontmostProjectProvider != nil }

    init(
        editor: EditorViewModel,
        exportQueue: ExportQueue = .shared,
        skillStore: SkillStore = .shared,
        visualSearchModel: any VisualSearchModelLoading = VisualModelLoader.shared
    ) {
        self.inAppEditor = editor
        self.frontmostProjectProvider = nil
        self.exportQueue = exportQueue
        self.skillStore = skillStore
        self.visualSearchModel = visualSearchModel
    }

    init(
        projectProvider: @escaping () -> VideoProject?,
        exportQueue: ExportQueue = .shared,
        skillStore: SkillStore = .shared,
        visualSearchModel: any VisualSearchModelLoading = VisualModelLoader.shared
    ) {
        self.inAppEditor = nil
        self.frontmostProjectProvider = projectProvider
        self.exportQueue = exportQueue
        self.skillStore = skillStore
        self.visualSearchModel = visualSearchModel
    }

    func bindProject(_ project: VideoProject?) {
        guard frontmostProjectProvider != nil else { return }
        boundProject = project
        hasResolvedProject = true
        sessionTimelineId = project?.editorViewModel.activeTimelineId
        lastTranscriptSession = nil
    }

    func setMCPClientInfo(_ clientInfo: MCPClientInfo) {
        mcpClientInfo = clientInfo
    }

    var lastTranscriptSession: TranscriptSession?

    func execute(
        name: String,
        args: [String: Any],
        source: String = "agent",
        sessionID: String? = nil
    ) async -> ToolResult {
        let origin = Analytics.Origin(source: source, sessionID: sessionID ?? analyticsSessionID)
        let call = EditHistory.ToolCall(name: name, arguments: JSONValue(jsonObject: args), client: mcpClientInfo?.name)
        return await EditHistory.$toolCall.withValue(call) {
            await Analytics.$origin.withValue(origin) {
                await executeWithOrigin(name: name, args: args, origin: origin)
            }
        }
    }

    static func droppingAutofilledBlanks(from args: [String: Any]) -> [String: Any] {
        args.filter { !($0.value is NSNull) && ($0.value as? String) != "" }
    }

    private func executeWithOrigin(
        name: String,
        args: [String: Any],
        origin: Analytics.Origin
    ) async -> ToolResult {
        let args = Self.droppingAutofilledBlanks(from: args)
        let started = ContinuousClock.now
        guard let tool = ToolName(rawValue: name),
              origin.source != "mcp"
                || ToolDefinitions.mcpServer.contains(where: { $0.name == tool }) else {
            let result = ToolResult.error("Unknown tool: \(name)")
            captureToolAnalytics(
                toolName: name,
                origin: origin,
                projectId: editor?.projectId,
                result: result,
                started: started,
                failureReason: "unknown_tool"
            )
            return result
        }
        activateMCPSessionIfNeeded(source: origin.source, toolName: tool.rawValue)
        bindOnlyOpenProjectIfUnresolved()

        // project tools act on AppState before editor is available
        switch tool {
        case .readSkill:
            let result = readSkill(args)
            captureToolAnalytics(
                toolName: tool.rawValue,
                origin: origin,
                projectId: editor?.projectId,
                result: result,
                started: started
            )
            return result
        case .editingProfiles:
            let templates: MotionTemplateLibrary?
            do {
                templates = try await MotionTemplateCatalog.shared.load()
            } catch {
                Log.agent.error("editing_profiles could not load the template library: \(Log.detail(error))")
                templates = nil
            }
            let result = editingProfiles(args, templates: templates)
            captureToolAnalytics(
                toolName: tool.rawValue,
                origin: origin,
                projectId: editor?.projectId,
                result: result,
                started: started
            )
            return result
        case .manageTemplates, .manageSkills:
            let result: ToolResult
            do {
                result = tool == .manageSkills ? try await manageSkills(args) : try await manageTemplates(args)
            } catch let error as ToolError {
                result = .error(error.message)
            } catch {
                result = .error(error.localizedDescription)
            }
            captureToolAnalytics(
                toolName: tool.rawValue,
                origin: origin,
                projectId: editor?.projectId,
                result: result,
                started: started
            )
            return result
        case .manageProject:
            let result = await manageProject(args)
            captureToolAnalytics(
                toolName: tool.rawValue,
                origin: origin,
                projectId: editor?.projectId,
                result: result,
                started: started
            )
            return result
        default:
            break
        }

        guard let editor else {
            let result = ToolResult.error(unavailableEditorMessage)
            captureToolAnalytics(
                toolName: tool.rawValue,
                origin: origin,
                projectId: nil,
                result: result,
                started: started,
                failureReason: "editor_unavailable"
            )
            return result
        }
        if sessionTimelineId == nil { sessionTimelineId = editor.activeTimelineId }
        let activeTimelineIdBefore = editor.activeTimelineId
        let followedActiveTimeline = sessionTimelineId == activeTimelineIdBefore
        let nonAgentMutationRevisionBefore = editor.nonAgentTimelineMutationRevision
        let before = editor.timelines
        let idsBefore = currentIdUniverse(editor)
        let result: ToolResult
        var readRevision: Int?
        Log.agent.notice(
            "tool start name=\(tool.rawValue)",
            telemetry: "Agent tool started",
            data: ["tool": tool.rawValue, "projectId": editor.projectId ?? "unknown"]
        )
        do {
            try requireSessionTimeline(for: tool, editor: editor)
            let resolved = try expandingIdPrefixes(in: args, editor: editor)
            readRevision = editor.beginAgentTimelineRead(
                timelineReadActivity(for: tool, args: resolved, editor: editor)
            )
            result = try await run(tool, editor, resolved)
        } catch let err as ToolError {
            result = .error(err.message)
        } catch {
            result = .error(error.localizedDescription)
        }
        if let readRevision {
            editor.endAgentTimelineRead(readRevision, succeeded: !result.isError)
        }
        if !result.isError, tool.retargetsSessionTimeline(followedActiveTimeline: followedActiveTimeline) {
            sessionTimelineId = editor.activeTimelineId
        }
        let timelineChanged = editor.timelines != before
        if !result.isError,
           timelineChanged,
           tool.publishesTimelineChanges,
           editor.nonAgentTimelineMutationRevision == nonAgentMutationRevisionBefore,
           editor.activeTimelineId == activeTimelineIdBefore,
           let previousTimeline = before.first(where: { $0.id == activeTimelineIdBefore }) {
            publishAgentChanges(
                before: previousTimeline,
                after: editor.timeline,
                editor: editor
            )
        }
        let elapsed = started.duration(to: .now).seconds
        let telemetry = result.isError ? "Agent tool failed" : "Agent tool finished"
        let payload: Telemetry.Payload = [
            "tool": tool.rawValue,
            "durationSeconds": elapsed,
            "timelineChanged": timelineChanged
        ]
        if result.isError {
            Log.agent.warning(
                "tool failed name=\(tool.rawValue) duration=\(elapsed)",
                telemetry: telemetry,
                data: payload
            )
        } else {
            Log.agent.notice(
                "tool ok name=\(tool.rawValue) duration=\(elapsed)",
                telemetry: telemetry,
                data: payload
            )
        }
        captureToolAnalytics(
            toolName: tool.rawValue,
            origin: origin,
            projectId: editor.projectId,
            result: result,
            started: started,
            timelineChanged: timelineChanged
        )
        // Shorten on pre ∪ post ids: new ids and just-removed ids both stay short.
        return await shorteningIds(in: result, editor: editor, alsoKnown: idsBefore)
    }

    private func activateMCPSessionIfNeeded(source: String, toolName: String) {
        guard source == "mcp", mcpSessionActivation.activate() else { return }
        Analytics.capture(.mcpSessionActivated, properties: mcpSessionActivationProperties(toolName: toolName))
    }

    func mcpSessionActivationProperties(toolName: String) -> Analytics.Payload {
        var properties: Analytics.Payload = [
            "source": "mcp",
            "session_id": analyticsSessionID,
            "tool_name": toolName,
        ]
        if let mcpClientInfo {
            properties["client_info"] = mcpClientInfo.payload
        }
        return properties
    }

    private func captureToolAnalytics(
        toolName: String,
        origin: Analytics.Origin,
        projectId: String?,
        result: ToolResult,
        started: ContinuousClock.Instant? = nil,
        timelineChanged: Bool? = nil,
        failureReason: String? = nil
    ) {
        var payload: [String: Any] = [
            "tool_name": toolName,
            "source": origin.source,
            "project_id": projectId ?? "unknown",
            "session_id": origin.sessionID,
            "status": result.isError ? "failed" : "finished",
        ]
        if let started {
            payload["tool_duration_seconds"] = durationSeconds(since: started)
        }
        if let timelineChanged {
            payload["timeline_changed"] = timelineChanged
        }
        if let failureReason = failureReason ?? (result.isError ? "tool_error" : nil) {
            payload["failure_reason"] = failureReason
        }
        if let errorMessage = Self.sanitizedToolErrorMessage(result) {
            payload["error_message"] = errorMessage
        }
        Analytics.capture(.agentToolCalled, properties: payload)
    }

    static func sanitizedToolErrorMessage(_ result: ToolResult) -> String? {
        guard result.isError else { return nil }
        let message = result.content.compactMap { block -> String? in
            guard case .text(let text) = block else { return nil }
            return text
        }.joined(separator: "\n")
        guard !message.isEmpty else { return nil }
        return String(message.prefix(2_048))
            .replacingOccurrences(
                of: #"(?:https?|file)://[^\s\"']+"#,
                with: "[url redacted]",
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"/(?:Users|Volumes|private|tmp)(?:/[^\r\n]*)?"#,
                with: "[path redacted]",
                options: .regularExpression
            )
    }

    private func durationSeconds(since started: ContinuousClock.Instant) -> Double {
        let duration = started.duration(to: .now)
        return Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    private func run(_ tool: ToolName, _ editor: EditorViewModel, _ args: [String: Any]) async throws -> ToolResult {
        switch tool {
        case .getTimeline:   return try getTimeline(editor, args)
        case .getMedia:      return try getMedia(editor, args)
        case .inspectMedia:  return try await inspectMedia(editor, args)
        case .captureFrame:  return try await captureFrame(editor, args)
        case .getTranscript: return try await getTranscript(editor, args)
        case .detectBeats:   return try await detectBeats(editor, args)
        case .checkCuts:     return try await checkCuts(editor, args)
        case .tightenCuts:   return try await tightenCuts(editor, args)
        case .analyzeGaze:   return try await analyzeGaze(editor, args)
        case .inspectTimeline: return try await inspectTimeline(editor, args)
        case .searchMedia:   return try await searchMedia(editor, args)
        case .applyColor:    return try applyColor(editor, args)
        case .applyEffect:   return try applyEffect(editor, args)
        case .setMasks:      return try setMasks(editor, args)
        case .setSpeedRamp:  return try setSpeedRamp(editor, args)
        case .denoiseAudio:  return try denoiseAudio(editor, args)
        case .inspectColor:  return try await inspectColor(editor, args)
        case .addClips:         return try addClips(editor, args)
        case .insertClips:      return try insertClips(editor, args)
        case .removeClips:      return try removeClips(editor, args)
        case .manageClipLinks:  return try manageClipLinks(editor, args)
        case .manageTracks:     return try manageTracks(editor, args)
        case .moveClips:        return try moveClips(editor, args)
        case .applyLayout:      return try applyLayout(editor, args)
        case .swapClipMedia:    return try swapClipMedia(editor, args)
        case .setClipProperties: return try setClipProperties(editor, args)
        case .copyClipSettings: return try copyClipSettings(editor, args)
        case .setKeyframes:     return try setKeyframes(editor, args)
        case .splitClips:       return try splitClips(editor, args)
        case .rippleDeleteRanges: return try rippleDeleteRanges(editor, args)
        case .removeWords:   return try await removeWords(editor, args)
        case .removeSilence: return try removeSilence(editor, args)
        case .syncClips:     return try await syncClips(editor, args)
        case .manageMulticam: return try await manageMulticam(editor, args)
        case .changeCam:     return try changeCam(editor, args)
        case .getMulticam:   return try getMulticam(editor, args)
        case .undo:          return try undo(editor)
        case .redo:          return try redo(editor)
        case .addTexts:      return try addTexts(editor, args)
        case .updateText:    return try updateText(editor, args)
        case .addShapes:     return apply(try ShapeTools.addShapes(editor.agentProjectState, args), to: editor)
        case .updateShapes:  return try updateShapes(editor, args)
        case .addCaptions:   return try await addCaptions(editor, args)
        case .exportProject: return try await exportProject(editor, args)
        case .manageExports: return try manageExports(editor, args)
        case .importMedia:   return try await importMedia(editor, args)
        case .editingProfiles: return editingProfiles(args)
        case .manageTemplates: return try await manageTemplates(args)
        case .addTemplate:   return try await addTemplate(editor, args)
        case .editTemplate:  return try await editTemplate(editor, args)
        case .writeStoryboard: return try await writeStoryboard(editor, args)
        case .getStoryboard: return try await getStoryboard(editor, args)
        case .organizeMedia: return try organizeMedia(editor, args)
        case .setProjectSettings: return try setProjectSettings(editor, args)
        case .createTimeline:     return try createTimeline(editor, args)
        case .setActiveTimeline:  return try setActiveTimeline(editor, args)
        case .manageTimelines:    return try manageTimelines(editor, args)
        case .setPlayhead:        return try setPlayhead(editor, args)
        case .manageMarkers:      return try manageMarkers(editor, args)
        case .readSkill:     return readSkill(args)
        case .manageSkills:  return try await manageSkills(args)
        case .manageProject:
            return await manageProject(args)
        }
    }

    func readSkill(_ args: [String: Any]) -> ToolResult {
        do {
            let text = try SkillTools.readSkill(args, skills: skillStore.skills, body: skillStore.body(for:))
            if let id = args["id"] as? String {
                Analytics.captureSkillRead(
                    skillID: id,
                    skillSHA: skillStore.contentSHA(for: id),
                    skillOrigin: skillStore.origin(for: id).rawValue
                )
            }
            return .ok(text)
        } catch {
            return .error((error as? ToolError)?.message ?? error.localizedDescription)
        }
    }

    func undo(_ editor: EditorViewModel) throws -> ToolResult {
        guard editor.undo.undoLatest() != nil else {
            throw ToolError("Nothing to undo.")
        }
        return .ok("Undid the latest action. The timeline is restored to its state before that edit; re-read with get_timeline or get_transcript before editing again.")
    }

    func redo(_ editor: EditorViewModel) throws -> ToolResult {
        guard let actionName = editor.undo.redoLatest() else {
            throw ToolError("Nothing to redo.")
        }
        return .ok(agentJSONString(["redone": actionName, "notes": ["Re-read with get_timeline or get_transcript before editing again."]]) ?? "{}")
    }

    // Shared helpers used by tool extensions in other files.

    func asset(_ id: String, editor: EditorViewModel, label: String = "Media asset") throws -> MediaAsset {
        guard let asset = editor.mediaAssets.first(where: { $0.id == id }) else {
            throw ToolError("\(label) not found: \(id)")
        }
        return asset
    }

    /// Media asset, or a synthetic stand-in when `id` names a timeline (nest insertion).
    func clipSource(_ id: String, editor: EditorViewModel, path: String) throws -> MediaAsset {
        let media = try PlacementTools.clipSource(id, in: editor.agentProjectState, path: path)
        if let asset = editor.mediaAssets.first(where: { $0.id == id }) { return asset }
        let stand = MediaAsset(
            id: media.id,
            url: URL(fileURLWithPath: "/dev/null"),
            type: .sequence,
            name: editor.timeline(for: id)?.name ?? id,
            duration: media.durationSeconds
        )
        stand.sourceWidth = media.sourceWidth
        stand.sourceHeight = media.sourceHeight
        stand.hasAudio = media.hasAudio
        return stand
    }

}

private extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}

