import Foundation
import VideroCore

/// import_media in the Windows engine: files are probed by the host and referenced in place, as the Import button does.
extension Engine {
    static let importIsNotUndoableNote = "Imports aren't undo steps in Videro for Windows; undo reverses the latest timeline edit."

    mutating func importMedia(_ request: ImportTools.Request, requestId: Int) throws -> EngineResponse {
        guard let projectURL else { throw ToolError("No project is open; cannot import") }
        if let folderPath = request.folderPath {
            _ = try FolderPaths.resolve(folderPath, folders: manifest.folders)
        }
        let file: URL
        var written: URL?
        switch request.source {
        case .url:
            throw ToolError("import_media: source.url isn't available in Videro for Windows yet. Download the file, then import it with source.path.")
        case .matte:
            throw ToolError("import_media: source.matte isn't available in Videro for Windows yet.")
        case .path(let path):
            var isDirectory = ObjCBool(false)
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
                throw ToolError("File not found: \(path)")
            }
            if isDirectory.boolValue {
                throw ToolError("import_media: importing a folder isn't available in Videro for Windows yet. Import its files one at a time with source.path.")
            }
            file = URL(fileURLWithPath: path)
            try Self.requireImportable(try ImportTools.clipType(ofFile: file))
        case .bytes(let base64, let mimeType):
            let (data, fileExtension) = try ImportTools.decodeBytes(base64: base64, mimeType: mimeType)
            guard let type = ClipType(fileExtension: fileExtension) else {
                throw ToolError("Unsupported mimeType '\(mimeType)'. \(ImportTools.acceptedMimeTypesMessage)")
            }
            try Self.requireImportable(type)
            let media = projectURL.appendingPathComponent(ProjectPackage.mediaDirectoryName, isDirectory: true)
            file = media.appendingPathComponent(ImportTools.importedFilename(fileExtension: fileExtension))
            do {
                try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
                try data.write(to: file, options: .atomic)
            } catch {
                throw ToolError("Failed to write bytes to disk: \(error.localizedDescription)")
            }
            written = file
        }

        let entry: MediaManifestEntry
        do {
            let probes = try host.probeMedia([file.path], requestId: requestId)
            guard case .entry(let probed) = Self.libraryEntry(for: probes[0], projectURL: projectURL) else {
                throw ToolError("Could not read media file: \(file.lastPathComponent)")
            }
            entry = probed
        } catch {
            if let written { try? FileManager.default.removeItem(at: written) }
            throw error
        }

        var imported = entry
        if let name = request.name { imported.name = name }
        if let folderPath = request.folderPath {
            imported.folderId = try FolderPaths.resolveOrCreate(folderPath, folders: manifest.folders) { name, parent in
                let folder = MediaFolder(name: name, parentFolderId: parent)
                manifest.folders.append(folder)
                return folder.id
            }.id
        }
        manifest.entries.append(imported)
        edited = true
        var response = EngineResponse(id: requestId, ok: true, changed: true, project: projectSummary(), editState: editState)
        response.toolResult = AgentToolReply(
            text: ImportTools.readyReceipt(mediaRef: imported.id, name: imported.name, type: imported.type, note: Self.importIsNotUndoableNote),
            isError: false
        )
        return response
    }

    private static func requireImportable(_ type: ClipType) throws {
        if type == .lottie || type == .subtitle {
            throw ToolError("import_media: \(type == .lottie ? "Lottie" : "subtitle") files can't be imported in Videro for Windows yet.")
        }
    }
}
