import Foundation
import VideroCore

/// A timeline as it was when its video export was queued, so later edits don't reach the render.
struct ExportSnapshot {
    let timeline: Timeline
    let entries: [String: MediaManifestEntry]
    let projectURL: URL?
}

/// The export sheet's choices, named by VideroCore's raw values.
public struct ExportSettingsRequest: Decodable, Sendable {
    var destination: String
    var timelineId: String?
    var codec: String?
    var resolution: String?
    var timelineFormat: String?
    var fcpxmlVersion: String?
    var fcpxmlTarget: String?
    var path: String?
}

/// A job for the app's export queue. Video is rendered by the app from `video.snapshotId`; documents carry
/// their contents; a Videro project is packaged by `videro-engine package` from `package`.
public struct PreparedExport: Encodable, Sendable {
    enum Kind: String, Encodable { case video, document, videro }
    var kind: Kind
    var path: String
    var filename: String
    var source: String
    var projectId: String
    var formatName: String
    var warnings: [String]
    var video: VideoExportJob?
    var contents: String?
    var package: PackageRequest?
}

public struct VideoExportJob: Encodable, Sendable {
    var snapshotId: String
    var width: Int
    var height: Int
    var fps: Int
    var totalFrames: Int
    /// h264, h265, prores or hevcHDR.
    var codec: String
    var hdrTransfer: String?
    /// Bits per second, from the size estimate the export sheet shows.
    var bitRate: Int64
    var audioPlan: AudioPlan
}

public struct PackageRequest: Codable, Sendable {
    var projectFile: ProjectFile
    var manifest: MediaManifest
    var sourceProjectPath: String?
    var destinationPath: String
}

public struct ExportOptions: Encodable, Sendable {
    struct Option: Encodable, Sendable {
        var id: String
        var title: String
        var detail: String?
        var summary: String?
        var compatibility: String?
    }
    var destinations: [Option]
    var codecs: [Option]
    var resolutions: [Option]
    var timelineFormats: [Option]
    var fcpxmlVersions: [Option]
    var fcpxmlTargets: [Option]
    var defaults: [String: String]
}

public struct ExportSummary: Encodable, Sendable {
    var duration: String
    var fps: Int
    var width: Int
    var height: Int
    var renderWidth: Int
    var renderHeight: Int
    var containerLabel: String
    var fileExtension: String
    var estimatedSize: String
    var videroMissing: Int
    var videroSize: String
    var projectId: String
}

extension Engine {
    mutating func handleExportCommand(_ request: EngineRequest) throws -> EngineResponse {
        var response = EngineResponse(id: request.id, ok: true)
        switch request.command {
        case "exportOptions":
            response.exportOptions = Self.exportOptions
        case "exportSummary":
            guard let settings = request.exportSettings else {
                throw EngineError(code: "invalid_request", message: "exportSummary requires exportSettings")
            }
            response.exportSummary = try exportSummary(settings)
        case "prepareExport":
            guard let settings = request.exportSettings, let path = settings.path, !path.isEmpty else {
                throw EngineError(code: "invalid_request", message: "prepareExport requires exportSettings with path")
            }
            response.preparedExport = try prepareExport(settings, url: URL(fileURLWithPath: path), requestId: request.id)
        case "releaseExport":
            guard let snapshotId = request.snapshotId else {
                throw EngineError(code: "invalid_request", message: "releaseExport requires snapshotId")
            }
            exportSnapshots[snapshotId] = nil
        default:
            throw EngineError(code: "unknown_command", message: "Unknown command \(request.command)")
        }
        return response
    }

    func exportFrame(snapshotId: String, frame: Int) throws -> FrameLayers {
        guard let snapshot = exportSnapshots[snapshotId] else {
            throw EngineError(code: "export_not_found", message: "No export snapshot \(snapshotId)")
        }
        return Self.layers(of: snapshot.timeline, entries: snapshot.entries, projectURL: snapshot.projectURL, frame: frame)
    }

    static var exportOptions: ExportOptions {
        typealias Option = ExportOptions.Option
        return ExportOptions(
            destinations: ExportDestination.allCases.map { Option(id: $0.rawValue, title: $0.title) },
            codecs: VideoCodec.allCases.map { Option(id: $0.rawValue, title: $0.rawValue, detail: $0.containerLabel) },
            resolutions: ExportResolution.allCases.map { Option(id: $0.rawValue, title: $0.title) },
            timelineFormats: TimelineExportFormat.allCases.map {
                Option(id: $0.rawValue, title: $0.rawValue, detail: [$0.extensionLabel, $0.versionLabel].filter { !$0.isEmpty }.joined(separator: " "),
                       summary: $0.summary, compatibility: $0.compatibilityLabel)
            },
            fcpxmlVersions: FCPXMLVersion.allCases.map { Option(id: $0.rawValue, title: $0.rawValue, detail: $0.compatibilityNote) },
            fcpxmlTargets: FCPXMLTarget.allCases.map { Option(id: $0.rawValue, title: $0.displayName) },
            defaults: [
                "destination": ExportDestination.video.rawValue,
                "codec": VideoCodec.h264.rawValue,
                "resolution": ExportResolution.matchTimeline.rawValue,
                "timelineFormat": TimelineExportFormat.fcpxml.rawValue,
                "fcpxmlVersion": FCPXMLVersion.default.rawValue,
                "fcpxmlTarget": FCPXMLTarget.default.rawValue,
            ]
        )
    }

    private func exportSummary(_ settings: ExportSettingsRequest) throws -> ExportSummary {
        let timeline = try settings.timelineId.map(timeline(_:)) ?? activeTimeline()
        let codec = VideoCodec(rawValue: settings.codec ?? "") ?? .h264
        let resolution = ExportResolution(rawValue: settings.resolution ?? "") ?? .matchTimeline
        let render = resolution.renderSize(for: CGSize(width: Double(timeline.width), height: Double(timeline.height)))
        let seconds = Double(timeline.totalFrames) / Double(max(1, timeline.fps))
        let format = ExportDestination(rawValue: settings.destination) == .timeline
            ? (TimelineExportFormat(rawValue: settings.timelineFormat ?? "") ?? .fcpxml).exportFormat
            : codec.exportFormat
        let videro = ExportDestination(rawValue: settings.destination) == .videroProject
            ? VideroProjectExporter.summary(entries: manifest.entries, projectURL: projectURL)
            : VideroProjectExporter.Summary()
        return ExportSummary(
            duration: formatTimecode(frame: timeline.totalFrames, fps: timeline.fps),
            fps: timeline.fps,
            width: timeline.width,
            height: timeline.height,
            renderWidth: Int(render.width),
            renderHeight: Int(render.height),
            containerLabel: codec.containerLabel,
            fileExtension: format.fileExtension,
            estimatedSize: ByteCountFormatter.string(fromByteCount: codec.estimatedBytes(seconds: seconds, renderSize: render), countStyle: .file),
            videroMissing: videro.missing,
            videroSize: ByteCountFormatter.string(fromByteCount: videro.bytes, countStyle: .file),
            projectId: projectId
        )
    }

    private func activeTimeline() throws -> Timeline {
        guard let file else { throw EngineError(code: "no_project", message: "Open a project first") }
        return file.activeTimelineId.flatMap { id in file.timelines.first { $0.id == id } } ?? file.timelines[0]
    }

    /// The export sheet's job, written to `url`.
    private mutating func prepareExport(_ settings: ExportSettingsRequest, url: URL, requestId: Int) throws -> PreparedExport {
        guard let destination = ExportDestination(rawValue: settings.destination) else {
            throw EngineError(code: "invalid_request", message: "Unknown export destination \(settings.destination)")
        }
        switch destination {
        case .video:
            guard let codec = VideoCodec(rawValue: settings.codec ?? ""), let resolution = ExportResolution(rawValue: settings.resolution ?? "") else {
                throw EngineError(code: "invalid_request", message: "A video export needs a codec and resolution")
            }
            let timeline = try settings.timelineId.map(timeline(_:)) ?? activeTimeline()
            guard timeline.totalFrames > 0 else {
                throw EngineError(code: "timeline_empty", message: "Add clips to the timeline to export it")
            }
            let prepared = try prepareVideo(timeline, format: codec.exportFormat, resolution: resolution, url: url, source: "manual")
            retainSnapshot(for: prepared, timeline: timeline)
            return prepared
        case .timeline:
            guard let format = TimelineExportFormat(rawValue: settings.timelineFormat ?? ""),
                  let version = FCPXMLVersion(rawValue: settings.fcpxmlVersion ?? FCPXMLVersion.default.rawValue),
                  let target = FCPXMLTarget(rawValue: settings.fcpxmlTarget ?? FCPXMLTarget.default.rawValue) else {
                throw EngineError(code: "invalid_request", message: "A timeline export needs a format, version and target")
            }
            let timeline = try settings.timelineId.map(timeline(_:)) ?? activeTimeline()
            do {
                return try prepareDocument(timeline, format: format.exportFormat, version: version, target: target,
                                           url: url, source: "manual", warnings: [], requestId: requestId)
            } catch let error as ToolError {
                throw EngineError(code: "export_failed", message: error.message)
            }
        case .videroProject:
            return try prepareVideroProject(url: url, source: "manual")
        }
    }

    func prepareVideo(_ timeline: Timeline, format: ExportFormat, resolution: ExportResolution, url: URL, source: String) throws -> PreparedExport {
        let render = resolution.renderSize(for: CGSize(width: Double(timeline.width), height: Double(timeline.height)))
        let entries = Dictionary(manifest.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let codec = switch format {
        case .h264: "h264"
        case .h265: "h265"
        case .prores: "prores"
        default: "hevcHDR"
        }
        return PreparedExport(
            kind: .video, path: url.path, filename: url.lastPathComponent, source: source, projectId: projectId,
            formatName: format.displayName, warnings: [],
            video: VideoExportJob(
                snapshotId: UUID().uuidString, width: Int(render.width), height: Int(render.height), fps: timeline.fps,
                totalFrames: timeline.totalFrames, codec: codec, hdrTransfer: format.hdrTransfer(for: timeline.outputColorSpace)?.rawValue,
                bitRate: (VideoCodec(exportFormat: format) ?? .h264).estimatedBytes(seconds: 1, renderSize: render) * 8,
                audioPlan: Self.audioPlan(of: timeline, entries: entries, projectURL: projectURL)
            )
        )
    }

    /// Keeps the timeline the queued video export renders until the app releases it.
    mutating func retainSnapshot(for prepared: PreparedExport, timeline: Timeline) {
        guard let video = prepared.video else { return }
        let entries = Dictionary(manifest.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        exportSnapshots[video.snapshotId] = ExportSnapshot(timeline: timeline, entries: entries, projectURL: projectURL)
    }

    func prepareDocument(
        _ timeline: Timeline, format: ExportFormat, version: FCPXMLVersion, target: FCPXMLTarget,
        url: URL, source: String, warnings: [String], requestId: Int
    ) throws -> PreparedExport {
        let media = ExportMediaLibrary(manifest: manifest, projectURL: projectURL)
        let timelines = file?.timelines ?? [timeline]
        let resolve: (String) -> Timeline? = { id in timelines.first { $0.id == id } }
        let contents: String
        if format == .fcpxml {
            let refs = FCPXMLDocument.timecodeMediaRefs(timeline: timeline, resolveTimeline: resolve)
            contents = FCPXMLDocument.render(timeline: timeline, media: media, resolveTimeline: resolve, version: version, target: target,
                                             startTimecodes: try sourceTimecodes(refs, media: media, requestId: requestId))
        } else {
            let refs = XMEMLDocument.timecodeMediaRefs(timeline: timeline, resolveTimeline: resolve)
            contents = XMEMLDocument.render(timeline: timeline, media: media, resolveTimeline: resolve,
                                            startFrameCache: try sourceTimecodes(refs, media: media, requestId: requestId))
        }
        return PreparedExport(kind: .document, path: url.path, filename: url.lastPathComponent, source: source, projectId: projectId,
                              formatName: format.displayName, warnings: warnings, contents: contents)
    }

    func prepareVideroProject(url: URL, source: String) throws -> PreparedExport {
        guard let file else { throw EngineError(code: "no_project", message: "Open a project first") }
        return PreparedExport(
            kind: .videro, path: url.path, filename: url.lastPathComponent, source: source, projectId: projectId,
            formatName: "Videro Project", warnings: [],
            package: PackageRequest(projectFile: file, manifest: manifest, sourceProjectPath: projectURL?.path, destinationPath: url.path)
        )
    }

    /// The export queue groups jobs by project, as the Mac's does.
    var projectId: String { projectURL?.standardizedFileURL.path ?? "" }

    /// Each file's start timecode: its timecode track as the app's FFmpeg reads it, else Sony rtmd or BWF in its bytes.
    private func sourceTimecodes(_ refs: Set<String>, media: ExportMediaLibrary, requestId: Int) throws -> [String: SourceTimecode] {
        let urls = refs.sorted().compactMap { ref in media.resolveURL(for: ref).map { (ref, $0) } }
        guard !urls.isEmpty else { return [:] }
        let tracks = try host.sourceTimecodes(urls.map(\.1.path), requestId: requestId)
        var timecodes: [String: SourceTimecode] = [:]
        for (ref, url) in urls {
            if let track = tracks[url.path], let timecode = SourceTimecode(display: track.timecode, rateNum: track.rateNum, rateDen: track.rateDen) {
                timecodes[ref] = timecode
            } else if let data = try? Data(contentsOf: url, options: .alwaysMapped), let timecode = SourceTimecode.embedded(in: data) {
                timecodes[ref] = timecode
            }
        }
        return timecodes
    }
}

/// Packages a project for `videro-engine package`, reporting each step as one JSON line.
public enum ProjectPackaging {
    public enum Event: Encodable {
        case staging(path: String)
        case progress(Double)
        case done(VideroProjectExporter.Report)
        case failed(String)

        private enum CodingKeys: String, CodingKey { case type, path, value, report, message }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .staging(let path):
                try container.encode("staging", forKey: .type)
                try container.encode(path, forKey: .path)
            case .progress(let value):
                try container.encode("progress", forKey: .type)
                try container.encode(value, forKey: .value)
            case .done(let report):
                try container.encode("done", forKey: .type)
                try container.encode(report, forKey: .report)
            case .failed(let message):
                try container.encode("failed", forKey: .type)
                try container.encode(message, forKey: .message)
            }
        }
    }

    public static func run(_ request: PackageRequest, emit: @escaping @Sendable (Event) -> Void) {
        do {
            let report = try VideroProjectExporter.export(
                projectFile: request.projectFile,
                manifest: request.manifest,
                sourceProjectURL: request.sourceProjectPath.map { URL(fileURLWithPath: $0, isDirectory: true) },
                to: URL(fileURLWithPath: request.destinationPath, isDirectory: true),
                progress: { emit(.progress($0)) },
                onStaging: { emit(.staging(path: $0.path)) }
            )
            emit(.done(report))
        } catch {
            emit(.failed(error.localizedDescription))
        }
    }
}

/// A file's timecode track: its first timecode as displayed, at the track's frame rate.
struct TimecodeTrack: Decodable {
    var timecode: String
    var rateNum: Int
    var rateDen: Int
}

struct SourceTimecodesCallback: Encodable {
    var callback = "sourceTimecodes"
    var id: Int
    var paths: [String]
}

struct SourceTimecodesReply: Decodable {
    var timecodes: [String: TimecodeTrack]
    var error: String?
}

/// `{"callback":"enqueueExport",…}`: adds a job to the app's export queue.
struct EnqueueExportCallback: Encodable {
    var callback = "enqueueExport"
    var id: Int
    var job: PreparedExport
}

struct EnqueueExportReply: Decodable {
    var jobId: String?
    var started: Bool?
    var queuePosition: Int?
    var error: String?
}

/// `{"callback":"exportJobs",…}`: every job in the app's export queue, oldest first.
struct ExportJobsCallback: Encodable {
    var callback = "exportJobs"
    var id: Int
}

struct ExportJobRow: Decodable {
    var jobId: String
    var projectId: String
    var filename: String
    var path: String
    var status: ExportJobStatus
    var progress: Double
    var queuePosition: Int?
    var error: String?
    var warnings: [String]
    var videroReport: VideroProjectExporter.Report?
}

struct ExportJobsReply: Decodable {
    var jobs: [ExportJobRow]
}

struct CancelExportCallback: Encodable {
    var callback = "cancelExport"
    var id: Int
    var jobId: String
}

struct CancelExportReply: Decodable {
    var accepted: Bool
}

extension HostLink {
    func sourceTimecodes(_ paths: [String], requestId: Int) throws -> [String: TimecodeTrack] {
        let reply: SourceTimecodesReply = try call(SourceTimecodesCallback(id: requestId, paths: paths))
        if let error = reply.error { throw ToolError("Videro couldn't read source timecodes: \(error)") }
        return reply.timecodes
    }

    func enqueueExport(_ job: PreparedExport, requestId: Int) throws -> ExportSubmission {
        let reply: EnqueueExportReply = try call(EnqueueExportCallback(id: requestId, job: job))
        if let error = reply.error { throw ToolError("export_project: \(error)") }
        guard let jobId = reply.jobId else { throw ToolError("export_project: the export queue didn't accept the job.") }
        return ExportSubmission(jobId: jobId, started: reply.started ?? false, queuePosition: reply.queuePosition ?? 0)
    }

    func exportJobs(requestId: Int) throws -> [ExportJobRow] {
        let reply: ExportJobsReply = try call(ExportJobsCallback(id: requestId))
        return reply.jobs
    }

    func cancelExport(_ jobId: String, requestId: Int) throws -> Bool {
        let reply: CancelExportReply = try call(CancelExportCallback(id: requestId, jobId: jobId))
        return reply.accepted
    }
}

extension Engine {
    /// export_project: VideroCore's rules, queued in the app's export queue.
    mutating func exportProject(_ project: AgentProjectState, _ args: [String: Any], requestId: Int) throws -> String {
        let request = try ExportTools.exportProjectRequest(project, args)
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
        let reserved = Set(try host.exportJobs(requestId: requestId).filter(\.status.isPending).map { URL(fileURLWithPath: $0.path).standardizedFileURL.path })
        let projectName = projectURL?.deletingPathExtension().lastPathComponent ?? "Untitled Project"
        let url = try ExportTools.destination(for: request, projectName: projectName, downloads: downloads) {
            reserved.contains($0.standardizedFileURL.path)
        }
        let warnings = ExportTools.nestWarnings(request, resolveTimeline: project.timeline(for:))
        let prepared: PreparedExport
        switch request.mode {
        case .video:
            prepared = try prepareVideo(request.timeline!, format: request.format, resolution: request.resolution, url: url, source: "agent")
            retainSnapshot(for: prepared, timeline: request.timeline!)
        case .xml, .fcpxml:
            prepared = try prepareDocument(request.timeline!, format: request.format, version: .default, target: request.fcpxmlTarget,
                                           url: url, source: "agent", warnings: warnings, requestId: requestId)
        case .videro:
            prepared = try prepareVideroProject(url: url, source: "agent")
        }
        let submission: ExportSubmission
        do {
            submission = try host.enqueueExport(prepared, requestId: requestId)
        } catch {
            if let video = prepared.video { exportSnapshots[video.snapshotId] = nil }
            throw error
        }
        return try ExportTools.exportReceipt(request, submission: submission, path: url.path, warnings: warnings)
    }

    /// manage_exports over the app's export queue, limited to this project's jobs.
    func manageExports(_ args: [String: Any], requestId: Int) throws -> String {
        let request = try ExportTools.manageExportsRequest(args)
        let jobs = try host.exportJobs(requestId: requestId).filter { $0.projectId == projectId }.map(\.summary)
        switch request {
        case .list:
            return try ExportTools.listReply(jobs)
        case .cancel(let jobId):
            let job = jobs.first { $0.jobId.lowercased() == jobId.lowercased() }
            return try ExportTools.cancelReply(job) { try host.cancelExport(job!.jobId, requestId: requestId) }
        }
    }
}

private extension ExportJobRow {
    var summary: ExportJobSummary {
        ExportJobSummary(jobId: jobId, filename: filename, path: path, status: status, progress: progress,
                         queuePosition: queuePosition, error: error, warnings: warnings, videroReport: videroReport)
    }
}
