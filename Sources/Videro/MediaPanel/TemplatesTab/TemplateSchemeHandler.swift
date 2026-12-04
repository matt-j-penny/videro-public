import Foundation
import UniformTypeIdentifiers
import WebKit

/// Serves one template folder at `videro-template://template/…`. WebKit blocks fetch() and scripts with
/// integrity checks on file:// pages; a real origin lets templates load their own models, data and libraries.
@MainActor
final class TemplateSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "videro-template"
    private let root: URL
    /// Served in place of the file at this address, so an edited page keeps its folder's scripts and assets.
    private let pageOverride: (url: URL, html: Data)?
    private var stopped = Set<ObjectIdentifier>()

    init(root: URL) {
        self.root = root.standardizedFileURL
        pageOverride = nil
    }

    init(root: URL, page: URL, html: String) {
        let root = root.standardizedFileURL
        self.root = root
        pageOverride = Self.address(of: page, in: root).map { ($0, Data(html.utf8)) }
    }

    /// The page's address inside its folder, or nil when it sits outside the folder.
    func url(for page: URL) -> URL? {
        Self.address(of: page, in: root)
    }

    private static func address(of page: URL, in root: URL) -> URL? {
        let path = page.standardizedFileURL.path
        guard path.hasPrefix(root.path + "/") else { return nil }
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = "template"
        components.path = String(path.dropFirst(root.path.count))
        return components.url
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        if let pageOverride, let url = task.request.url, url.path == pageOverride.url.path,
           let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
               "Content-Type": "text/html; charset=utf-8", "Content-Length": String(pageOverride.html.count),
           ]) {
            task.didReceive(response)
            task.didReceive(pageOverride.html)
            task.didFinish()
            return
        }
        guard let url = task.request.url, let file = file(for: url) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let id = ObjectIdentifier(task)
        let range = task.request.value(forHTTPHeaderField: "Range")
        Task {
            let result: Result<Payload, Error>
            do { result = .success(try await Self.read(file, range: range)) } catch { result = .failure(error) }
            guard stopped.remove(id) == nil else { return }
            switch result {
            case .success(let payload):
                guard let response = HTTPURLResponse(
                    url: url, statusCode: payload.status, httpVersion: "HTTP/1.1", headerFields: payload.headers
                ) else { return task.didFailWithError(URLError(.cannotParseResponse)) }
                task.didReceive(response)
                task.didReceive(payload.data)
                task.didFinish()
            case .failure(let error):
                task.didFailWithError(error)
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        stopped.insert(ObjectIdentifier(task))
    }

    private func file(for url: URL) -> URL? {
        let file = root.appendingPathComponent(url.path).standardizedFileURL
        return file.path.hasPrefix(root.path + "/") ? file : nil
    }

    struct Payload: Sendable {
        let data: Data
        let status: Int
        let headers: [String: String]
    }

    @concurrent
    static func read(_ file: URL, range: String?) async throws -> Payload {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let size = Int(try handle.seekToEnd())
        var headers = [
            "Content-Type": UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream",
            "Accept-Ranges": "bytes",
        ]
        if let range, let bytes = byteRange(range, size: size) {
            try handle.seek(toOffset: UInt64(bytes.lowerBound))
            let data = try handle.read(upToCount: bytes.count) ?? Data()
            headers["Content-Range"] = "bytes \(bytes.lowerBound)-\(bytes.lowerBound + data.count - 1)/\(size)"
            headers["Content-Length"] = String(data.count)
            return Payload(data: data, status: 206, headers: headers)
        }
        try handle.seek(toOffset: 0)
        let data = try handle.readToEnd() ?? Data()
        headers["Content-Length"] = String(data.count)
        return Payload(data: data, status: 200, headers: headers)
    }

    /// The first range of a `bytes=` header, clamped to the file; nil when it can't be satisfied.
    nonisolated static func byteRange(_ header: String, size: Int) -> Range<Int>? {
        guard header.hasPrefix("bytes="), size > 0,
              let spec = header.dropFirst("bytes=".count).split(separator: ",").first else { return nil }
        let bounds = spec.trimmingCharacters(in: .whitespaces).split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2 else { return nil }
        if bounds[0].isEmpty {
            guard let suffix = Int(bounds[1]), suffix > 0 else { return nil }
            return max(0, size - suffix)..<size
        }
        guard let start = Int(bounds[0]), start >= 0, start < size else { return nil }
        let end = bounds[1].isEmpty ? size - 1 : min(Int(bounds[1]) ?? -1, size - 1)
        guard end >= start else { return nil }
        return start..<(end + 1)
    }
}
