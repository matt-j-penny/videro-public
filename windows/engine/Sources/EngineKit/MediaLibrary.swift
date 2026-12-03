import Foundation
import VideroCore

/// Arguments of the media panel's library commands. Each change is one undo step covering timelines and library together.
struct MediaLibraryRequest: Decodable {
    /// The folder acted on, or the destination folder; nil is the library's top level.
    var folderId: String?
    var name: String?
    var mediaId: String?
    var mediaIds: [String]?
    var folderIds: [String]?
    var timelineIds: [String]?
    var paths: [String]?
    var path: String?
    var hex: String?
    var aspect: String?
    var timelineId: String?
    var query: String?
    var transcriptDirectory: String?
}

/// What a library command made or found, for the panel to select or show.
public struct MediaLibraryReply: Encodable, Sendable {
    public var folderId: String?
    public var mediaIds: [String]?
    public var width: Int?
    public var height: Int?
    public var hits: [TranscriptHit]?
}

public struct TranscriptHit: Encodable, Sendable {
    public var mediaId: String
    public var start: Double
    public var end: Double
    public var text: String
}

extension Engine {
    static let mediaLibraryCommands: Set<String> = [
        "createFolder", "renameFolder", "renameMedia", "moveToFolder", "deleteMediaItems", "importMedia",
        "relinkMedia", "createMatte", "matteSize", "searchTranscripts",
    ]

    /// The media panel's commands, behind one call site to keep the dispatcher's debug stack frame small.
    mutating func mediaLibraryCommand(line: String, command: String, requestId: Int) throws -> EngineResponse {
        let r = try JSONDecoder().decode(MediaLibraryRequest.self, from: Data(line.utf8))
        guard file != nil else { throw EngineError(code: "no_project", message: "Open a project first") }
        func need<T>(_ value: T?, _ what: String) throws -> T {
            guard let value else { throw EngineError(code: "invalid_request", message: "\(command) requires \(what)") }
            return value
        }
        switch command {
        case "createFolder":
            try requireFolder(r.folderId)
            let folder = MediaFolder(name: MediaLibraryNaming.newFolderName, parentFolderId: r.folderId)
            var response = try editDocument(timelineId: activeTimelineId, actionName: "New Folder", requestId: requestId) { project, library in
                library.folders.append(folder)
                Self.move(r, to: folder.id, project: &project, library: &library)
            }
            response.library = MediaLibraryReply(folderId: folder.id)
            return response
        case "renameFolder":
            let id = try need(r.folderId, "folderId"), name = try Self.itemName(r.name)
            guard let i = manifest.folders.firstIndex(where: { $0.id == id }) else { throw Self.folderNotFound(id) }
            return try editDocument(timelineId: activeTimelineId, actionName: "Rename Folder", requestId: requestId) { $1.folders[i].name = name }
        case "renameMedia":
            let id = try need(r.mediaId, "mediaId"), name = try Self.itemName(r.name)
            let i = try entryIndex(id)
            return try editDocument(timelineId: activeTimelineId, actionName: "Rename Asset", requestId: requestId) { $1.entries[i].name = name }
        case "moveToFolder":
            return try moveToFolder(r, requestId: requestId)
        case "deleteMediaItems":
            return try deleteMediaItems(mediaIds: Set(r.mediaIds ?? []), folderIds: Set(r.folderIds ?? []),
                                        timelineIds: Set(r.timelineIds ?? []), requestId: requestId)
        case "importMedia":
            let paths = try need(r.paths, "paths")
            guard !paths.isEmpty, paths.count <= 10_000 else { throw EngineError(code: "invalid_request", message: "importMedia requires 1 to 10000 paths") }
            try requireFolder(r.folderId)
            return try importPaths(paths, into: r.folderId, requestId: requestId)
        case "relinkMedia":
            return try relink(mediaId: try need(r.mediaId, "mediaId"), path: try need(r.path, "path"), requestId: requestId)
        case "createMatte", "matteSize":
            let aspect = try need(MatteAspect.parse(r.aspect), "aspect (Project, 16:9, 9:16, 1:1, 4:3, 9:14 or 2.4:1)")
            let canvas = try timeline(try need(r.timelineId, "timelineId"))
            let size = aspect.pixelSize(timelineWidth: canvas.width, timelineHeight: canvas.height)
            if command == "matteSize" {
                var response = EngineResponse(id: requestId, ok: true)
                response.library = MediaLibraryReply(width: size.width, height: size.height)
                return response
            }
            try requireFolder(r.folderId)
            guard let color = r.hex.flatMap(TextStyle.RGBA.init(hex:)) else {
                throw EngineError(code: "invalid_request", message: "createMatte requires hex as #RRGGBB")
            }
            return try createMatte(color: color, name: aspect.assetName(width: size.width, height: size.height),
                                   size: size, folderId: r.folderId, requestId: requestId)
        default:
            let query = try need(r.query, "query")
            let directory = URL(fileURLWithPath: try need(r.transcriptDirectory, "transcriptDirectory"), isDirectory: true)
            var response = EngineResponse(id: requestId, ok: true)
            response.library = MediaLibraryReply(hits: searchTranscripts(query, in: directory))
            return response
        }
    }

    var activeTimelineId: String { file!.activeTimelineId ?? file!.timelines[0].id }

    private static func itemName(_ raw: String?) throws -> String {
        let name = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw EngineError(code: "invalid_name", message: "A name can't be empty") }
        return name
    }

    private static func folderNotFound(_ id: String) -> EngineError {
        EngineError(code: "folder_not_found", message: "No folder \(id)")
    }

    private func requireFolder(_ id: String?) throws {
        if let id, !manifest.folders.contains(where: { $0.id == id }) { throw Self.folderNotFound(id) }
    }

    private func entryIndex(_ id: String) throws -> Int {
        guard let i = manifest.entries.firstIndex(where: { $0.id == id }) else {
            throw EngineError(code: "media_not_found", message: "No media \(id)")
        }
        return i
    }

    // MARK: Moving and deleting

    private mutating func moveToFolder(_ r: MediaLibraryRequest, requestId: Int) throws -> EngineResponse {
        try requireFolder(r.folderId)
        let actionName = (r.mediaIds ?? []).isEmpty && (r.timelineIds ?? []).isEmpty ? "Move Folder" : "Move to Folder"
        return try editDocument(timelineId: activeTimelineId, actionName: actionName, requestId: requestId) { project, library in
            Self.move(r, to: r.folderId, project: &project, library: &library)
        }
    }

    /// Moves the request's media, timelines and folders into `target`; a folder never moves into itself or below itself.
    private static func move(_ r: MediaLibraryRequest, to target: String?, project: inout [Timeline], library: inout MediaManifest) {
        let media = Set(r.mediaIds ?? []), timelines = Set(r.timelineIds ?? [])
        let folders = MediaFolderIndex(library.folders).movableFolderIds(Set(r.folderIds ?? []), to: target)
        for i in library.entries.indices where media.contains(library.entries[i].id) { library.entries[i].folderId = target }
        for i in library.folders.indices where folders.contains(library.folders[i].id) { library.folders[i].parentFolderId = target }
        for i in project.indices where timelines.contains(project[i].id) { project[i].folderId = target }
    }

    /// Deletes folders with what they hold, media with the clips using it, and timelines, keeping at least one timeline.
    mutating func deleteMediaItems(mediaIds: Set<String>, folderIds: Set<String>, timelineIds: Set<String>, requestId: Int) throws -> EngineResponse {
        let timelines = file!.timelines
        let deletion = MediaLibraryDeletion(folderIds: folderIds, mediaIds: mediaIds, timelineIds: timelineIds,
                                            manifest: manifest, timelines: timelines)
        guard deletion.itemCount > 0 else {
            if deletion.keepsLastTimeline { throw EngineError(code: "refused", message: MediaLibraryDeletion.lastTimelineRefusal) }
            return EngineResponse(id: requestId, ok: true, changed: false, project: projectSummary(), editState: editState)
        }
        let deleted = Set(deletion.timelineIds)
        let open = file!.openTimelineIds ?? []
        let fallback = deleted.contains(activeTimelineId)
            ? (open.first { !deleted.contains($0) } ?? timelines.first { !deleted.contains($0.id) }!.id) : nil
        if let fallback { activateTimeline(fallback) }
        var response = try editDocument(timelineId: activeTimelineId, actionName: deletion.actionName, requestId: requestId) { project, library in
            let removed = library.removeFolders(deletion.folderIds)
            let media = removed.mediaIds.union(deletion.mediaIds)
            library.entries.removeAll { media.contains($0.id) }
            project.removeAll { deleted.contains($0.id) }
            project.removeClips(referencingMedia: media)
            project.moveToTopLevel(fromFolders: removed.folderIds)
        }
        file!.openTimelineIds = file!.openTimelineIds?.filter { !deleted.contains($0) }
        for id in deleted { file!.viewStates?.removeValue(forKey: id) }
        response.project = projectSummary()
        response.timelineId = fallback
        if deletion.keepsLastTimeline { response.message = MediaLibraryDeletion.lastTimelineRefusal }
        return response
    }

    // MARK: Importing

    /// Imports files and folder trees as one undo step: folders become media folders, files keep their name without the extension.
    private mutating func importPaths(_ paths: [String], into folderId: String?, requestId: Int) throws -> EngineResponse {
        let projectURL = projectURL!
        // ponytail: Lottie and subtitle files need their own parsers on Windows; libraryEntry skips them as unsupported.
        let plan = MediaImportScanner.scan(roots: paths.map { .init(url: URL(fileURLWithPath: $0), parentFolderId: folderId) },
                                           isLottie: { _ in true })
        let probes = plan.files.isEmpty ? [] : try probe(plan.files.map(\.url.path), requestId: requestId)
        var skipped = plan.rejectedUnsupportedNames.map { SkippedPath(path: $0, reason: LibraryImport.SkipReason.unsupportedType.rawValue) }
        let folderIds = plan.folders.map { _ in UUID().uuidString }
        var imported: [MediaManifestEntry] = []
        for (file, probe) in zip(plan.files, probes) {
            switch Self.libraryEntry(for: probe, projectURL: projectURL) {
            case .entry(var entry):
                entry.name = file.name
                entry.folderId = MediaImportPlan.folderId(for: file.parent, plannedFolderIds: folderIds)
                imported.append(entry)
            case .skipped(let reason):
                skipped.append(SkippedPath(path: file.url.path, reason: reason.rawValue))
            }
        }
        let folders = plan.folders.enumerated().map { index, folder in
            MediaFolder(id: folderIds[index], name: folder.name,
                        parentFolderId: MediaImportPlan.folderId(for: folder.parent, plannedFolderIds: folderIds))
        }
        var response = try editDocument(timelineId: activeTimelineId, actionName: "Import Media", requestId: requestId) {
            $1.folders += folders
            $1.entries += imported
        }
        response.skippedPaths = skipped
        response.library = MediaLibraryReply(mediaIds: imported.map(\.id))
        return response
    }

    private func probe(_ paths: [String], requestId: Int) throws -> [ImportItem] {
        do {
            return try host.probeMedia(paths, requestId: requestId)
        } catch let error as ToolError {
            throw EngineError(code: "probe_failed", message: error.message)
        }
    }

    /// Points media at another file of the same type, keeping its id, name and folder, so its clips follow.
    private mutating func relink(mediaId: String, path: String, requestId: Int) throws -> EngineResponse {
        let i = try entryIndex(mediaId)
        let current = manifest.entries[i]
        let url = URL(fileURLWithPath: path)
        if let type = ClipType(fileExtension: url.pathExtension.lowercased()), type != current.type {
            throw EngineError(code: "refused", message: "Can't relink \"\(url.lastPathComponent)\". Required media type: \(current.type.trackLabel). Selected media type: \(type.trackLabel).")
        }
        let probed = try probe([url.path], requestId: requestId)[0]
        guard case .entry(let entry) = Self.libraryEntry(for: probed, projectURL: projectURL!) else {
            throw EngineError(code: "unreadable", message: "Can't relink \"\(url.lastPathComponent)\" — the file can't be read.")
        }
        return try editDocument(timelineId: activeTimelineId, actionName: "Relink Media", requestId: requestId) {
            $1.entries[i].source = entry.source
            $1.entries[i].duration = entry.duration
            $1.entries[i].sourceWidth = entry.sourceWidth
            $1.entries[i].sourceHeight = entry.sourceHeight
            $1.entries[i].sourceFPS = entry.sourceFPS
            $1.entries[i].hasAudio = entry.hasAudio
        }
    }

    /// Writes a solid-colour PNG into the project's media folder through the host, then adds it as image media.
    private mutating func createMatte(
        color: TextStyle.RGBA, name: String, size: (width: Int, height: Int), folderId: String?, requestId: Int
    ) throws -> EngineResponse {
        let url = projectURL!.appendingPathComponent(ProjectPackage.mediaDirectoryName, isDirectory: true)
            .appendingPathComponent(Matte.filename())
        try host.writeMatte(WriteMatteCallback(id: requestId, path: url.path, width: size.width, height: size.height,
                                               rgb: [color.r, color.g, color.b].map { Int(($0 * 255).rounded()) }))
        guard case .entry(var entry) = Self.libraryEntry(
            for: ImportItem(path: url.path, width: size.width, height: size.height), projectURL: projectURL!
        ) else { throw EngineError(code: "matte_failed", message: "Videro couldn't add the matte it wrote.") }
        entry.name = name
        entry.folderId = folderId
        var response = try editDocument(timelineId: activeTimelineId, actionName: "Create Matte", requestId: requestId) {
            $1.entries.append(entry)
        }
        response.library = MediaLibraryReply(mediaIds: [entry.id])
        return response
    }

    // MARK: Searching

    /// Spoken matches in the cached transcripts of the library's online video and audio, in library order.
    private func searchTranscripts(_ query: String, in directory: URL) -> [TranscriptHit] {
        let urls = Dictionary(manifest.entries.compactMap { entry -> (String, URL)? in
            guard entry.type == .video || entry.type == .audio,
                  let url = entry.expectedURL(projectURL: projectURL!), FileManager.default.fileExists(atPath: url.path) else { return nil }
            return (entry.id, url)
        }, uniquingKeysWith: { first, _ in first })
        let ids = manifest.entries.map(\.id).filter { urls[$0] != nil }
        // ponytail: reads each cached transcript per search; keep decoded transcripts if large libraries make typing lag.
        return TranscriptSearch.search(query: query, assetIds: ids) { id in
            guard let cache = try? TranscriptCacheKey.url(for: urls[id]!, in: directory),
                  let data = FileManager.default.contents(atPath: cache.path) else { return nil }
            return try? JSONDecoder().decode(TranscriptionResult.self, from: data)
        }.map { TranscriptHit(mediaId: $0.assetID, start: $0.start, end: $0.end, text: $0.text) }
    }
}
