import Foundation

/// Layout of a `.videro` project package.
public enum ProjectPackage {
    public static let fileExtension = "videro"
    public static let timelineFilename = "project.json"
    public static let manifestFilename = "media.json"
    public static let mediaDirectoryName = "media"
}

extension MediaManifestEntry {
    /// Where the entry's file should be; nil for project media when the project has no location yet.
    public func expectedURL(projectURL: URL?) -> URL? {
        switch source {
        case .external(let absolutePath):
            return URL(fileURLWithPath: absolutePath, isDirectory: false)
        case .project(let relativePath):
            guard let projectURL else { return nil }
            return projectURL.appendingPathComponent(relativePath, isDirectory: false)
        }
    }
}
