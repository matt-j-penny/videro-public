import Foundation

public struct MediaManifest: Codable, Sendable, Equatable {
    public var version: Int = 2
    public var entries: [MediaManifestEntry] = []
    public var folders: [MediaFolder] = []

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        entries = try c.decodeIfPresent([MediaManifestEntry].self, forKey: .entries) ?? []
        folders = try c.decodeIfPresent([MediaFolder].self, forKey: .folders) ?? []
    }

    public init() {}

    private enum CodingKeys: String, CodingKey { case version, entries, folders }
}

public struct MediaManifestEntry: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public var name: String
    public var type: ClipType
    public var source: MediaSource
    public var duration: Double
    public var sourceWidth: Int?
    public var sourceHeight: Int?
    public var sourceFPS: Double?
    public var hasAudio: Bool?
    public var folderId: String?
    public var generationStatus: String?
    public var importInput: MediaImportInput?
    /// Mouse clicks captured while a screen recording was made.
    public var clicks: [RecordedClick]?

    public init(
        id: String,
        name: String,
        type: ClipType,
        source: MediaSource,
        duration: Double,
        sourceWidth: Int? = nil,
        sourceHeight: Int? = nil,
        sourceFPS: Double? = nil,
        hasAudio: Bool? = nil,
        folderId: String? = nil,
        generationStatus: String? = nil,
        importInput: MediaImportInput? = nil,
        clicks: [RecordedClick]? = nil
    ) {
        self.id = id
        self.name = name
        self.type = type
        self.source = source
        self.duration = duration
        self.sourceWidth = sourceWidth
        self.sourceHeight = sourceHeight
        self.sourceFPS = sourceFPS
        self.hasAudio = hasAudio
        self.folderId = folderId
        self.generationStatus = generationStatus
        self.importInput = importInput
        self.clicks = clicks
    }
}

public struct MediaImportInput: Codable, Sendable, Equatable {
    public var sourceURL: String? = nil
    public var sourcePath: String? = nil
    public var createdAt: Date? = nil

    public init(sourceURL: String? = nil, sourcePath: String? = nil, createdAt: Date? = nil) {
        self.sourceURL = sourceURL
        self.sourcePath = sourcePath
        self.createdAt = createdAt
    }
}

public enum MediaSource: Codable, Sendable, Equatable {
    case external(absolutePath: String)
    case project(relativePath: String)
}
