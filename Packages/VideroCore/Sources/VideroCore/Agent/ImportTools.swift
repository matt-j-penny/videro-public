import Foundation

/// import_media: the request rules and receipts both platforms share. Each host imports the file its own way.
public enum ImportTools {
    public static let bytesMaxBase64Length = 15 * 1024 * 1024
    public static let acceptedMimeTypesMessage = "Accepted: video/mp4, video/quicktime, audio/mpeg, audio/wav, audio/aac, audio/mp4, audio/aiff, audio/x-caf, audio/flac, image/png, image/jpeg, image/tiff, image/heic, application/x-subrip, text/vtt."

    public enum Source {
        case path(String)
        case bytes(base64: String, mimeType: String)
        case url(String, mimeType: String?)
        case matte([String: Any])
    }

    public struct Request {
        public var source: Source
        public var name: String?
        /// Destination folder path, created when missing.
        public var folderPath: String?
    }

    public static func request(_ args: [String: Any]) throws -> Request {
        try validateUnknownKeys(args, allowed: ["source", "name", "folder"], path: "import_media")
        guard let source = args["source"] as? [String: Any] else {
            throw ToolError("Missing required 'source' object")
        }
        try validateUnknownKeys(source, allowed: ["url", "path", "bytes", "matte", "mimeType"], path: "source")
        let url = source.string("url")
        let path = source.string("path")
        let bytes = source.string("bytes")
        let matte = source["matte"] as? [String: Any]
        let mimeType = source.string("mimeType")
        let setCount = [url, path, bytes].compactMap { $0 }.count + (matte == nil ? 0 : 1)
        guard setCount == 1 else {
            throw ToolError("source must set exactly one of 'url', 'path', 'bytes', or 'matte' (got \(setCount))")
        }
        let resolved: Source
        if let path {
            resolved = .path(path)
        } else if let bytes {
            guard let mimeType else { throw ToolError("source.mimeType is required when source.bytes is set") }
            resolved = .bytes(base64: bytes, mimeType: mimeType)
        } else if let matte {
            resolved = .matte(matte)
        } else {
            resolved = .url(url!, mimeType: mimeType)
        }
        return Request(source: resolved, name: args.string("name"), folderPath: args.string("folder"))
    }

    /// The media type of a local file, by extension.
    public static func clipType(ofFile url: URL) throws -> ClipType {
        let ext = url.pathExtension.lowercased()
        guard let type = ClipType(fileExtension: ext) else {
            throw ToolError("Unsupported file extension '.\(ext)'. Supported: mov/mp4/m4v, mp3/wav/aac/m4a/aiff/aifc/caf/flac, png/jpg/jpeg/tiff/heic, json (Lottie), srt/vtt (subtitles).")
        }
        return type
    }

    /// Decoded inline bytes and the file extension their MIME type maps to.
    public static func decodeBytes(base64: String, mimeType: String) throws -> (data: Data, fileExtension: String) {
        guard base64.utf8.count <= bytesMaxBase64Length else {
            throw ToolError("source.bytes is too large (\(base64.utf8.count) chars; max \(bytesMaxBase64Length)). Use source.url or source.path for larger files.")
        }
        guard let fileExtension = fileExtension(forMime: mimeType) else {
            throw ToolError("Unsupported mimeType '\(mimeType)'. \(acceptedMimeTypesMessage)")
        }
        guard let data = Data(base64Encoded: base64, options: [.ignoreUnknownCharacters]), !data.isEmpty else {
            throw ToolError("source.bytes is not valid non-empty base64")
        }
        return (data, fileExtension)
    }

    /// A unique filename for imported bytes inside the project's media folder.
    public static func importedFilename(fileExtension: String) -> String {
        "imported-\(UUID().uuidString.prefix(8)).\(fileExtension)"
    }

    public static func fileExtension(forMime mime: String) -> String? {
        switch mime.lowercased() {
        case "video/mp4", "video/mpeg4": return "mp4"
        case "video/quicktime": return "mov"
        case "audio/mpeg", "audio/mp3": return "mp3"
        case "audio/wav", "audio/x-wav", "audio/wave": return "wav"
        case "audio/aac": return "aac"
        case "audio/mp4", "audio/m4a", "audio/x-m4a": return "m4a"
        case "audio/aiff", "audio/x-aiff": return "aiff"
        case "audio/aifc", "audio/x-aifc": return "aifc"
        case "audio/caf", "audio/x-caf": return "caf"
        case "audio/flac", "audio/x-flac": return "flac"
        case "image/png": return "png"
        case "image/jpeg", "image/jpg": return "jpg"
        case "image/tiff": return "tiff"
        case "image/heic", "image/heif": return "heic"
        case "application/json", "application/vnd.lottie+json": return "json"
        case "application/x-subrip", "text/srt": return "srt"
        case "text/vtt": return "vtt"
        default: return nil
        }
    }

    public static func readyReceipt(mediaRef: String, name: String, type: ClipType, note: String? = nil) -> String {
        var receipt = ["mediaRef": mediaRef, "name": name, "type": type.rawValue, "status": "ready"]
        receipt["note"] = note
        return agentJSONString(receipt) ?? "{}"
    }

    public static func folderReceipt(imported: Int, folders: Int, sourceName: String) -> String {
        agentJSONString([
            "status": "ready",
            "imported": imported,
            "folders": folders,
            "note": "Imported from '\(sourceName)', mirroring its structure. See get_media.",
        ] as [String: Any]) ?? "{}"
    }
}
