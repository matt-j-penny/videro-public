import AppKit
import PDFKit

/// Reads the text of a file attached to the chat, so an agent without file access can still use it.
enum ChatFileReader {
    /// Text files are read up to this many bytes; the agent is told when a file was cut short.
    static let maxBytes = AgentFileMention.maxCharacters * 4

    /// The file's text, or nil for folders and binary files.
    @concurrent
    static func text(of url: URL) async -> String? {
        do {
            guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory != true else { return nil }
            switch url.pathExtension.lowercased() {
            case "pdf":
                return PDFDocument(url: url)?.string
            case "rtf", "rtfd", "doc", "docx", "odt":
                return try NSAttributedString(url: url, options: [:], documentAttributes: nil).string
            default:
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                guard let data = try handle.read(upToCount: maxBytes), !data.contains(0) else { return nil }
                return String(decoding: data, as: UTF8.self)
            }
        } catch {
            Log.agent.warning("chat attachment unreadable ext=\(url.pathExtension): \(Log.detail(error))")
            return nil
        }
    }
}
