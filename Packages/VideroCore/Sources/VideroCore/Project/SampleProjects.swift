import Foundation

/// A sample project the home screen offers, from the backend's `v1/samples` list.
public struct SampleProjectSummary: Identifiable, Decodable, Sendable, Equatable {
    public let slug: String
    public let title: String
    public let posterUrl: String?

    public var id: String { slug }

    public static func decodeList(_ data: Data) throws -> [SampleProjectSummary] {
        try JSONDecoder().decode([SampleProjectSummary].self, from: data)
    }
}

public enum SampleProjectError: LocalizedError, Equatable {
    case notConfigured
    case http(Int)
    case malformed

    public var errorDescription: String? {
        switch self {
        case .notConfigured: "Backend not configured."
        case .http(let code): "Server returned HTTP \(code)."
        case .malformed: "The sample response was malformed."
        }
    }
}

/// A sample resolved by `v1/samples/resolve`: the package's documents and every file to download into it.
public struct SampleProjectPackage: Sendable {
    public struct Download: Sendable, Equatable {
        public let id: String
        /// Inside the package; never absolute and never leaving it.
        public let relativePath: String
        public let url: URL
    }

    public let title: String
    public let projectData: Data
    public let manifestData: Data
    public let posterURL: URL?
    public let downloads: [Download]

    /// The package's folder name, `<title>.videro`.
    public var packageName: String { "\(Self.safeName(title)).\(ProjectPackage.fileExtension)" }

    public static func resolveURL(base: URL, slug: String) throws -> URL {
        var components = URLComponents(url: base.appendingPathComponent("v1/samples/resolve"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "slug", value: slug)]
        guard let url = components?.url else { throw SampleProjectError.malformed }
        return url
    }

    public static func parse(_ data: Data) throws -> SampleProjectPackage {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let title = root["title"] as? String,
              let project = root["project"],
              let manifest = root["manifest"],
              let rawDownloads = root["downloads"] as? [[String: Any]]
        else { throw SampleProjectError.malformed }

        var downloads: [Download] = try rawDownloads.map { entry in
            guard let id = entry["id"] as? String,
                  let relativePath = entry["relativePath"] as? String,
                  let urlString = entry["url"] as? String,
                  let url = URL(string: urlString)
            else { throw SampleProjectError.malformed }
            return try download(id: id, relativePath: relativePath, url: url)
        }
        for entry in root["chat"] as? [[String: Any]] ?? [] {
            guard let name = entry["name"] as? String,
                  let urlString = entry["url"] as? String,
                  let url = URL(string: urlString)
            else { throw SampleProjectError.malformed }
            downloads.append(try download(id: name, relativePath: "\(ChatSessionStore.dirName)/\(name)", url: url))
        }
        guard let projectData = try? JSONSerialization.data(withJSONObject: project),
              let manifestData = try? JSONSerialization.data(withJSONObject: manifest)
        else { throw SampleProjectError.malformed }
        return SampleProjectPackage(
            title: title,
            projectData: projectData,
            manifestData: manifestData,
            posterURL: (root["posterUrl"] as? String).flatMap(URL.init(string:)),
            downloads: downloads
        )
    }

    private static func download(id: String, relativePath: String, url: URL) throws -> Download {
        let components = relativePath.split(whereSeparator: { $0 == "/" || $0 == "\\" })
        guard !components.isEmpty, !relativePath.hasPrefix("/"), !relativePath.hasPrefix("\\"),
              !relativePath.contains(":"), !components.contains(where: { $0 == ".." || $0 == "." }) else {
            throw SampleProjectError.malformed
        }
        return Download(id: id, relativePath: components.joined(separator: "/"), url: url)
    }

    public static func safeName(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\")
        let cleaned = name.components(separatedBy: invalid).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "Sample" : cleaned
    }
}
