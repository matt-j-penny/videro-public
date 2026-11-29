import Foundation

extension ToolExecutor {
    nonisolated static let remoteImportMaxBytes: Int64 = 5 * 1024 * 1024 * 1024
    nonisolated static let remoteImportRequestTimeout: TimeInterval = 15 * 60

    private struct ImportPathStatus: Sendable {
        let exists: Bool
        let isDirectory: Bool
    }

    private struct ImportedBytesFile: Sendable {
        let url: URL
        let filename: String
    }

    func importMedia(_ editor: EditorViewModel, _ args: [String: Any]) async throws -> ToolResult {
        let request = try ImportTools.request(args)
        let folderId = try resolveFolder(args, editor: editor)
        switch request.source {
        case .path(let path):
            return try await importFromPath(editor: editor, path: path, name: request.name, folderId: folderId)
        case .bytes(let base64, let mimeType):
            return try await importFromBytes(editor: editor, base64: base64, mimeType: mimeType, name: request.name, folderId: folderId)
        case .matte(let matte):
            return try await importMatte(editor: editor, matte: matte, name: request.name, folderId: folderId)
        case .url(let url, let mimeType):
            return try importFromURL(editor: editor, urlString: url, mimeOverride: mimeType, name: request.name, folderId: folderId)
        }
    }

    private func importFromPath(editor: EditorViewModel, path: String, name: String?, folderId: String?) async throws -> ToolResult {
        let fileURL = URL(fileURLWithPath: path)
        let status = await Task.detached(priority: .utility) {
            Self.importPathStatus(for: fileURL)
        }.value
        guard status.exists else {
            throw ToolError("File not found: \(path)")
        }
        if status.isDirectory {
            let summary = try await editor.importFinderItems([fileURL], into: folderId, applying: { mutation in
                editor.undo.perform("Import Media (Agent)", mutation)
            })
            guard summary.assetCount > 0 else {
                throw ToolError("No supported media found in folder: \(path)")
            }
            return .ok(ImportTools.folderReceipt(
                imported: summary.assetCount, folders: summary.folderCount, sourceName: fileURL.lastPathComponent
            ))
        }
        let type = try ImportTools.clipType(ofFile: fileURL)
        if type == .lottie, !LottieVideoGenerator.isLottie(at: fileURL) {
            throw ToolError("Unsupported Lottie file: \(fileURL.lastPathComponent)")
        }
        guard editor.projectURL != nil else {
            throw ToolError("No project is open; cannot import from path")
        }

        let asset = try editor.undo.perform("Import Media (Agent)") {
            guard let asset = editor.addMediaAsset(from: fileURL, finalize: false) else {
                throw ToolError("Failed to register imported asset")
            }
            applyImportMetadata(editor: editor, asset: asset, name: name, folderId: folderId)
            return asset
        }
        let finalized = await editor.finalizeImportedAsset(asset)
        editor.onProjectCheckpointRequired?()
        guard finalized else {
            throw ToolError("Could not read media file: \(fileURL.lastPathComponent)")
        }

        return .ok(ImportTools.readyReceipt(mediaRef: asset.id, name: asset.name, type: type))
    }

    private func importFromBytes(editor: EditorViewModel, base64: String, mimeType: String, name: String?, folderId: String?) async throws -> ToolResult {
        guard editor.projectURL != nil else {
            throw ToolError("No project is open; cannot import bytes")
        }
        let imported = try await Task.detached(priority: .userInitiated) {
            try Self.writeImportedBytes(base64: base64, mimeType: mimeType)
        }.value
        defer { try? FileManager.default.removeItem(at: imported.url) }
        guard let type = ClipType(fileExtension: imported.url.pathExtension.lowercased()) else {
            throw ToolError("Unsupported mimeType '\(mimeType)'. \(ImportTools.acceptedMimeTypesMessage)")
        }
        if type == .lottie, !LottieVideoGenerator.isLottie(at: imported.url) {
            throw ToolError("source.bytes is not a valid Lottie animation")
        }
        let committedURL = try await editor.commitStagedProjectMedia(imported.url, filename: imported.filename)
        let asset = editor.undo.perform("Import Media (Agent)") {
            let asset = editor.addMediaAsset(from: committedURL, type: type)
            applyImportMetadata(editor: editor, asset: asset, name: name, folderId: folderId)
            return asset
        }
        return .ok(ImportTools.readyReceipt(mediaRef: asset.id, name: asset.name, type: asset.type))
    }

    private func importFromURL(editor: EditorViewModel, urlString: String, mimeOverride: String?, name: String?, folderId: String?) throws -> ToolResult {
        guard let url = URL(string: urlString) else {
            throw ToolError("source.url is not a valid URL")
        }
        guard let scheme = url.scheme?.lowercased(), scheme == "https" else {
            throw ToolError("source.url must use https")
        }
        if url.user(percentEncoded: false) != nil || url.password(percentEncoded: false) != nil {
            throw ToolError("source.url must not embed credentials")
        }
        guard let host = url.host(percentEncoded: false), !host.isEmpty else {
            throw ToolError("source.url has no host")
        }

        let fileExt: String
        if let mimeOverride {
            guard let mapped = ImportTools.fileExtension(forMime: mimeOverride) else {
                throw ToolError("Unsupported mimeType '\(mimeOverride)'. \(ImportTools.acceptedMimeTypesMessage)")
            }
            fileExt = mapped
        } else {
            let urlExt = url.pathExtension.lowercased()
            guard !urlExt.isEmpty, ClipType(fileExtension: urlExt) != nil else {
                let shown = urlExt.isEmpty ? "(none)" : ".\(urlExt)"
                throw ToolError("Cannot infer media type from URL extension \(shown). Set source.mimeType to disambiguate (e.g. 'video/mp4', 'image/png').")
            }
            fileExt = urlExt
        }
        guard let type = ClipType(fileExtension: fileExt) else {
            throw ToolError("Unsupported file extension '.\(fileExt)'")
        }

        guard let projectURL = editor.projectURL else {
            throw ToolError("No project is open; cannot import from URL")
        }

        let displayName: String
        if let name {
            displayName = name
        } else {
            let stem = url.deletingPathExtension().lastPathComponent
            displayName = stem.isEmpty ? "Imported asset" : stem
        }

        let placeholder = createImportPlaceholder(
            editor: editor,
            projectURL: projectURL,
            type: type,
            fileExtension: fileExt,
            displayName: displayName,
            folderId: folderId,
            importInput: MediaImportInput(sourceURL: url.absoluteString, createdAt: Date())
        )

        Task { @MainActor [weak editor] in
            guard let editor else { return }
            await Self.downloadImportedAsset(asset: placeholder, remoteURL: url, editor: editor)
        }

        return .ok(agentJSONString([
            "mediaRef": placeholder.id,
            "type": type.rawValue,
            "status": "downloading",
            "note": "Downloading in the background. Poll get_media with ids:[\"\(placeholder.id)\"] until generationStatus clears.",
        ]) ?? "{}")
    }

    private func createImportPlaceholder(
        editor: EditorViewModel,
        projectURL: URL,
        type: ClipType,
        fileExtension: String,
        displayName: String,
        folderId: String?,
        importInput: MediaImportInput
    ) -> MediaAsset {
        let id = UUID().uuidString
        let mediaDir = projectURL.appendingPathComponent(Project.mediaDirectoryName, isDirectory: true)
        let destURL = mediaDir.appendingPathComponent("imported-\(id.prefix(8)).\(fileExtension)")
        let placeholder = MediaAsset(id: id, url: destURL, type: type, name: displayName)
        placeholder.folderId = folderId
        placeholder.importInput = importInput
        placeholder.generationStatus = .downloading
        editor.importMediaAsset(placeholder)
        editor.onProjectCheckpointRequired?()
        return placeholder
    }

    @MainActor
    private static func downloadImportedAsset(asset: MediaAsset, remoteURL: URL, editor: EditorViewModel) async {
        do {
            var request = URLRequest(url: remoteURL)
            request.timeoutInterval = remoteImportRequestTimeout
            let delegate = ImportDownloadDelegate(maxBytes: remoteImportMaxBytes)
            let (tempURL, response) = try await URLSession.shared.download(for: request, delegate: delegate)

            if let httpResp = response as? HTTPURLResponse, !(200..<300).contains(httpResp.statusCode) {
                await Task.detached(priority: .utility) {
                    try? FileManager.default.removeItem(at: tempURL)
                }.value
                throw ToolError("server returned HTTP \(httpResp.statusCode)")
            }

            asset.url = try await editor.commitStagedProjectMedia(tempURL, filename: asset.url.lastPathComponent, maxBytes: remoteImportMaxBytes)
            await finishImportedAsset(asset, editor: editor)
        } catch {
            let message = (error as? ToolError)?.message ?? error.localizedDescription
            Log.project.error("import_media download failed url=\(remoteURL.absoluteString) error=\(message)")
            failImportedAsset(asset, editor: editor, message: message)
        }
    }

    @MainActor
    private static func finishImportedAsset(_ asset: MediaAsset, editor: EditorViewModel) async {
        let finalized = await editor.finalizeImportedAsset(asset)
        guard finalized else {
            editor.onProjectCheckpointRequired?()
            return
        }
        asset.importInput = nil
        editor.updateManifestMetadata(for: [asset])
        editor.onProjectCheckpointRequired?()
    }

    @MainActor
    private static func failImportedAsset(_ asset: MediaAsset, editor: EditorViewModel, message: String) {
        asset.generationStatus = .failed(message)
        editor.updateManifestMetadata(for: [asset])
        editor.onProjectCheckpointRequired?()
    }

    private func applyImportMetadata(editor: EditorViewModel, asset: MediaAsset, name: String?, folderId: String?) {
        if let name {
            asset.name = name
            if let idx = editor.mediaManifest.entries.firstIndex(where: { $0.id == asset.id }) {
                editor.mediaManifest.entries[idx].name = name
            }
        }
        if let folderId {
            editor.moveAssetsToFolder(assetIds: [asset.id], folderId: folderId)
        }
    }

    private nonisolated static func importPathStatus(for url: URL) -> ImportPathStatus {
        var isDirectory = ObjCBool(false)
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        return ImportPathStatus(exists: exists, isDirectory: isDirectory.boolValue)
    }

    private nonisolated static func writeImportedBytes(base64: String, mimeType: String) throws -> ImportedBytesFile {
        let (data, fileExt) = try ImportTools.decodeBytes(base64: base64, mimeType: mimeType)
        do {
            let stagedURL = try FileIO.stageData(data, pathExtension: fileExt)
            return ImportedBytesFile(url: stagedURL, filename: ImportTools.importedFilename(fileExtension: fileExt))
        } catch {
            throw ToolError("Failed to write bytes to disk: \(error.localizedDescription)")
        }
    }

    private func importMatte(
        editor: EditorViewModel, matte: [String: Any], name: String?, folderId: String?
    ) async throws -> ToolResult {
        try validateUnknownKeys(matte, allowed: ["hex", "aspectRatio"], path: "source.matte")
        guard let hex = matte.string("hex")?.trimmingCharacters(in: .whitespacesAndNewlines), !hex.isEmpty
        else { throw ToolError("source.matte requires 'hex'.") }
        let aspect: MatteAspect
        if let raw = matte.string("aspectRatio") {
            guard let parsed = MatteAspect.parse(raw) else {
                throw ToolError("source.matte: unknown aspectRatio '\(raw)'. Use one of \(MatteAspect.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            aspect = parsed
        } else {
            aspect = .project
        }
        let asset = try await editor.createMatte(hex: hex, aspect: aspect, folderId: folderId, name: name)
        return .ok(ImportTools.readyReceipt(mediaRef: asset.id, name: asset.name, type: asset.type))
    }
}

fileprivate final class ImportDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let maxBytes: Int64
    init(maxBytes: Int64) { self.maxBytes = maxBytes }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        if totalBytesExpectedToWrite > 0 && totalBytesExpectedToWrite > maxBytes {
            downloadTask.cancel()
            return
        }
        if totalBytesWritten > maxBytes {
            downloadTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // No-op: the async download(for:delegate:) API copies the temp file for us.
    }
}
