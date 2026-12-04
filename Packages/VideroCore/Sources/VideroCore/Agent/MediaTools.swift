import Foundation

/// get_media: the media library inventory.
public enum MediaTools {
    public static func getMedia(_ project: AgentProjectState, _ args: [String: Any]) throws -> String {
        try validateUnknownKeys(args, allowed: ["ids", "folder", "pending"], path: "get_media")
        let folders = project.manifest.folders
        let idFilter = Set(args.stringArray("ids"))
        let pendingOnly = args["pending"] as? Bool ?? false
        var folderScope: Set<String>?
        if let folderPath = args.string("folder") {
            folderScope = MediaFolderIndex(folders).idsIncludingDescendants([try FolderPaths.folderId(atPath: folderPath, folders: folders)])
        }

        var assets: [[String: Any]] = []
        for entry in project.manifest.entries {
            if !idFilter.isEmpty && !idFilter.contains(entry.id) { continue }
            let status = entry.generationStatus
            let pending = status != nil && status != "none"
            if pendingOnly && !pending { continue }
            if let folderScope {
                guard let f = entry.folderId, folderScope.contains(f) else { continue }
            }
            var a: [String: Any] = ["id": entry.id, "name": entry.name, "type": entry.type.rawValue]
            if entry.duration > 0 { a["durationSeconds"] = entry.duration }
            if let w = entry.sourceWidth, let h = entry.sourceHeight { a["width"] = w; a["height"] = h }
            if let fps = entry.sourceFPS { a["fps"] = fps }
            if entry.hasAudio == true, entry.type == .video { a["hasAudio"] = true }
            if let path = FolderPaths.pathString(entry.folderId, folders: folders) { a["folder"] = path }
            if pending, let status { a["generationStatus"] = status }
            if let clicks = entry.clicks, !clicks.isEmpty { a["clickCount"] = clicks.count }
            if let path = project.mediaPaths[entry.id] { a["path"] = path }
            if project.offlineMediaIds.contains(entry.id) { a["offline"] = true }
            assets.append(a)
        }

        var payload: [String: Any] = ["assets": assets]
        // Full inventory only on unfiltered reads; filtered reads (polling) stay minimal.
        if idFilter.isEmpty && !pendingOnly && folderScope == nil {
            let folderPaths = FolderPaths.allPaths(folders)
            if !folderPaths.isEmpty { payload["folders"] = folderPaths }
            payload["timelines"] = TimelineReading.detailedTimelineEntries(project.timelines, activeTimelineId: project.timeline.id, folders: folders)
        }
        guard let json = agentJSONString(roundJSONFloatingPointNumbers(payload, toPlaces: 3)) else {
            throw ToolError("Failed to encode media library")
        }
        return json
    }
}
