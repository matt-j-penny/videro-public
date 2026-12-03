import Foundation

/// Where an export job is in its queue; the raw values are the manage_exports contract.
public enum ExportJobStatus: String, Codable, Sendable {
    case waiting = "queued"
    case preparing
    case exporting = "rendering"
    case canceling
    case completed
    case failed
    case canceled

    public var isRunning: Bool {
        switch self {
        case .preparing, .exporting, .canceling: true
        default: false
        }
    }

    public var isFinished: Bool {
        switch self {
        case .completed, .failed, .canceled: true
        default: false
        }
    }

    public var isPending: Bool { self == .waiting || isRunning }
}

public enum ExportProjectMode: String, Sendable {
    case video
    case xml
    case fcpxml
    case videro

    init(named raw: String?) throws {
        guard let raw else {
            self = .video
            return
        }
        guard let mode = Self(rawValue: raw.normalizedExportOption) else {
            throw ToolError("export_project: mode must be video, xml, fcpxml, or videro")
        }
        self = mode
    }

    public func fileExtension(format: ExportFormat) -> String {
        switch self {
        case .video, .xml, .fcpxml: format.fileExtension
        case .videro: ProjectPackage.fileExtension
        }
    }

    func label(format: ExportFormat) -> String {
        self == .videro ? "Videro Project" : format.displayName
    }
}

/// A validated export_project call. `timeline` is nil for videro mode, which packages every timeline.
public struct ExportProjectRequest: Sendable {
    public let mode: ExportProjectMode
    public let format: ExportFormat
    public let resolution: ExportResolution
    public let fcpxmlTarget: FCPXMLTarget
    public let timeline: Timeline?
    public let outputPath: String?
    public let overwrite: Bool
}

/// What the export queue answered when a job was added.
public struct ExportSubmission: Sendable {
    public let jobId: String
    public let started: Bool
    public let queuePosition: Int

    public init(jobId: String, started: Bool, queuePosition: Int) {
        self.jobId = jobId
        self.started = started
        self.queuePosition = queuePosition
    }
}

/// One export job as manage_exports lists it.
public struct ExportJobSummary: Sendable {
    public let jobId: String
    public let filename: String
    public let path: String
    public let status: ExportJobStatus
    public let progress: Double
    public let queuePosition: Int?
    public let error: String?
    public let warnings: [String]
    public let videroReport: VideroProjectExporter.Report?

    public init(jobId: String, filename: String, path: String, status: ExportJobStatus, progress: Double,
                queuePosition: Int?, error: String?, warnings: [String], videroReport: VideroProjectExporter.Report?) {
        self.jobId = jobId
        self.filename = filename
        self.path = path
        self.status = status
        self.progress = progress
        self.queuePosition = queuePosition
        self.error = error
        self.warnings = warnings
        self.videroReport = videroReport
    }
}

public enum ManageExportsRequest: Sendable {
    case list
    case cancel(jobId: String)
}

/// export_project and manage_exports: argument rules, destinations and receipts. Each app runs its own queue.
public enum ExportTools {
    public static func exportProjectRequest(_ project: AgentProjectState, _ args: [String: Any]) throws -> ExportProjectRequest {
        let input: ExportProjectArgs = try decodeToolArgs(args, path: "export_project")
        let mode = try ExportProjectMode(named: input.mode)

        if mode != .video {
            if input.codec != nil {
                throw ToolError("export_project: codec only applies to video mode")
            }
            if input.resolution != nil {
                throw ToolError("export_project: resolution only applies to video mode")
            }
        }

        let format: ExportFormat = switch mode {
        case .video: try videoCodec(named: input.codec)
        case .xml, .videro: .xml
        case .fcpxml: .fcpxml
        }
        let resolution = mode == .video ? try exportPreset(named: input.resolution) : .matchTimeline

        var timeline: Timeline? = project.timeline
        if let id = input.timelineId {
            guard mode != .videro else {
                throw ToolError("export_project: timelineId doesn't apply to videro mode — the package carries every timeline")
            }
            guard let t = project.timeline(for: id) else {
                throw ToolError("export_project: no timeline with id '\(id)'. get_timeline lists the project's timelines.")
            }
            timeline = t
        }
        if mode == .videro { timeline = nil }
        if mode == .video, (timeline?.totalFrames ?? 0) <= 0 {
            throw ToolError("export_project: timeline is empty")
        }

        var target = FCPXMLTarget.default
        if mode == .fcpxml, let raw = input.fcpxmlTarget {
            guard let parsed = FCPXMLTarget(rawValue: raw) else {
                throw ToolError("export_project: fcpxmlTarget must be 'resolve' or 'fcp'")
            }
            target = parsed
        }

        return ExportProjectRequest(
            mode: mode, format: format, resolution: resolution, fcpxmlTarget: target, timeline: timeline,
            outputPath: input.outputPath, overwrite: input.overwrite ?? true
        )
    }

    /// The file the export writes: `outputPath` checked against the mode, or a unique project-named file in `downloads`.
    public static func destination(
        for request: ExportProjectRequest,
        projectName: String,
        downloads: URL,
        isReserved: (URL) -> Bool
    ) throws -> URL {
        let fm = FileManager.default
        let expectedExtension = request.mode.fileExtension(format: request.format)
        guard let outputPath = request.outputPath else {
            do {
                try fm.createDirectory(at: downloads, withIntermediateDirectories: true)
            } catch {
                throw ToolError("export_project: Downloads folder not found")
            }
            return uniqueURL(downloads.appendingPathComponent("\(projectName).\(expectedExtension)"), isReserved: isReserved)
        }

        let expanded = NSString(string: outputPath).expandingTildeInPath
        guard isAbsolutePath(expanded) else {
            throw ToolError("export_project: outputPath must be absolute")
        }
        let rawURL = URL(fileURLWithPath: expanded)
        let rawExtension = rawURL.pathExtension.lowercased()
        var url = rawURL
        if rawExtension.isEmpty {
            url.appendPathExtension(expectedExtension)
        } else if rawExtension != expectedExtension {
            throw ToolError("export_project: \(request.mode.label(format: request.format)) exports must use .\(expectedExtension)")
        }

        var isDirectory = ObjCBool(false)
        if fm.fileExists(atPath: expanded, isDirectory: &isDirectory),
           isDirectory.boolValue,
           !(request.mode == .videro && rawExtension == expectedExtension) {
            throw ToolError("export_project: outputPath must include a filename")
        }

        let parent = url.deletingLastPathComponent()
        var parentIsDirectory = ObjCBool(false)
        guard fm.fileExists(atPath: parent.path, isDirectory: &parentIsDirectory), parentIsDirectory.boolValue else {
            throw ToolError("export_project: output directory does not exist")
        }
        url = url.standardizedFileURL
        if !request.overwrite, fm.fileExists(atPath: url.path) {
            throw ToolError("export_project: output file already exists")
        }
        return url
    }

    /// Interchange formats skip nested timelines that are empty or missing.
    public static func nestWarnings(_ request: ExportProjectRequest, resolveTimeline: (String) -> Timeline?) -> [String] {
        guard request.mode == .xml || request.mode == .fcpxml, let timeline = request.timeline else { return [] }
        let dropped = timeline.tracks.flatMap(\.clips).count {
            $0.sourceClipType == .sequence && $0.mediaType != .audio
                && (resolveTimeline($0.mediaRef)?.totalFrames ?? 0) == 0
        }
        guard dropped > 0 else { return [] }
        let clips = dropped == 1 ? "clip was" : "clips were"
        return ["\(dropped) nested timeline \(clips) skipped because the source timeline is empty or missing."]
    }

    public static func exportReceipt(_ request: ExportProjectRequest, submission: ExportSubmission, path: String, warnings: [String]) throws -> String {
        var payload: [String: Any] = [
            "status": submission.started ? "started" : "queued",
            "jobId": submission.jobId,
            "queuePosition": submission.queuePosition,
            "mode": request.mode.rawValue,
            "path": path,
            "note": "The export is available in the Export dialog.",
        ]
        if let timeline = request.timeline {
            payload["format"] = request.format.displayName
            payload["timeline"] = timeline.name
            payload["durationFrames"] = timeline.totalFrames
            payload["durationSeconds"] = Double(timeline.totalFrames) / Double(max(1, timeline.fps))
            payload["fps"] = timeline.fps
        }
        if !warnings.isEmpty { payload["warnings"] = warnings }
        return try json(payload, tool: "export_project")
    }

    public static func manageExportsRequest(_ args: [String: Any]) throws -> ManageExportsRequest {
        let input: ManageExportsArgs = try decodeToolArgs(args, path: "manage_exports")
        switch input.action {
        case "list":
            guard input.jobId == nil else {
                throw ToolError("manage_exports: jobId only applies to cancel")
            }
            return .list
        case "cancel":
            guard let id = input.jobId, UUID(uuidString: id) != nil else {
                throw ToolError("manage_exports: cancel requires a valid jobId")
            }
            return .cancel(jobId: id)
        default:
            throw ToolError("manage_exports: action must be list or cancel")
        }
    }

    /// `jobs` are the current project's, oldest first; the reply lists them newest first.
    public static func listReply(_ jobs: [ExportJobSummary]) throws -> String {
        let exports = jobs.reversed().map { job -> [String: Any] in
            var row: [String: Any] = [
                "jobId": job.jobId,
                "filename": job.filename,
                "path": job.path,
                "status": job.status.rawValue,
                "progress": Int((job.progress * 100).rounded()),
            ]
            if let position = job.queuePosition { row["queuePosition"] = position }
            if let error = job.error { row["error"] = error }
            if !job.warnings.isEmpty { row["warnings"] = job.warnings }
            if let report = job.videroReport {
                row["result"] = [
                    "collectedMediaRefs": report.collected,
                    "copiedInternalMediaCount": report.copiedInternal,
                    "missingMedia": report.missing.map { ["id": $0.id, "name": $0.name] },
                    "totalBytes": report.totalBytes,
                ] as [String: Any]
            }
            return row
        }
        return try json(["exports": Array(exports)], tool: "manage_exports")
    }

    /// Cancels `job` through `cancel`, which asks the queue and reports whether it accepted.
    public static func cancelReply(_ job: ExportJobSummary?, cancel: () throws -> Bool) throws -> String {
        guard let job else {
            throw ToolError("manage_exports: export not found in the current project")
        }
        let status: String
        let requested: Bool
        switch job.status {
        case .waiting:
            _ = try cancel()
            status = "removed"
            requested = true
        case .preparing, .exporting:
            requested = try cancel()
            status = requested ? "canceling" : job.status.rawValue
        case .canceling:
            status = "canceling"
            requested = true
        case .completed, .failed, .canceled:
            status = job.status.rawValue
            requested = false
        }
        return try json([
            "jobId": job.jobId,
            "filename": job.filename,
            "status": status,
            "cancellationRequested": requested,
        ], tool: "manage_exports")
    }

    private static func json(_ payload: [String: Any], tool: String) throws -> String {
        guard let json = agentJSONString(payload) else {
            throw ToolError("\(tool): failed to encode export report")
        }
        return json
    }

    private static func uniqueURL(_ url: URL, isReserved: (URL) -> Bool) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) || isReserved(url) else { return url }
        let directory = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        var index = 2
        while true {
            let filename = ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)"
            let candidate = directory.appendingPathComponent(filename)
            if !fm.fileExists(atPath: candidate.path), !isReserved(candidate) { return candidate }
            index += 1
        }
    }

    private static func isAbsolutePath(_ path: String) -> Bool {
        #if os(Windows)
        let scalars = Array(path.unicodeScalars.prefix(3))
        if scalars.count == 3, CharacterSet.letters.contains(scalars[0]), scalars[1] == ":", scalars[2] == "\\" || scalars[2] == "/" {
            return true
        }
        return path.hasPrefix("\\\\")
        #else
        return path.hasPrefix("/")
        #endif
    }

    private static func videoCodec(named raw: String?) throws -> ExportFormat {
        guard let raw else { return .h264 }
        switch raw.normalizedExportOption {
        case "h.264", "h264": return VideoCodec.h264.exportFormat
        case "h.265", "h265", "hevc": return VideoCodec.h265.exportFormat
        case "prores": return VideoCodec.prores.exportFormat
        default:
            throw ToolError("export_project: codec must be H.264, H.265, or ProRes")
        }
    }

    private static func exportPreset(named raw: String?) throws -> ExportResolution {
        guard let raw else { return .matchTimeline }
        switch raw.normalizedExportOption {
        case "720p": return .r720p
        case "1080p": return .r1080p
        case "2k": return .r1440p
        case "4k": return .r4k
        case "matchtimeline": return .matchTimeline
        default:
            throw ToolError("export_project: resolution must be 720p, 1080p, 2K, 4K, or Match Timeline")
        }
    }
}

private struct ExportProjectArgs: DecodableToolArgs {
    static let allowedKeys: Set<String> = ["mode", "codec", "resolution", "outputPath", "overwrite", "fcpxmlTarget", "timelineId"]

    var mode: String?
    var codec: String?
    var resolution: String?
    var outputPath: String?
    var overwrite: Bool?
    var fcpxmlTarget: String?
    var timelineId: String?
}

private struct ManageExportsArgs: DecodableToolArgs {
    static let allowedKeys: Set<String> = ["action", "jobId"]

    let action: String
    var jobId: String?
}

private extension String {
    var normalizedExportOption: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .components(separatedBy: .whitespacesAndNewlines).joined()
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")
    }
}
