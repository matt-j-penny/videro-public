import CoreGraphics
import Foundation
import ImageIO
import Observation

struct MotionTemplate: Codable, Identifiable, Equatable, Sendable {
    struct Technical: Codable, Equatable, Sendable {
        let width: Int
        let height: Int
    }

    let id: String
    let name: String
    /// Relative to the library root the template comes from.
    let path: String
    let description: String
    let technical: Technical

    var isPortrait: Bool { technical.height > technical.width }

    func matches(_ query: String) -> Bool {
        query.isEmpty
            || name.localizedStandardContains(query)
            || description.localizedStandardContains(query)
    }
}

/// The bundled templates plus the user's own, each read from its own root.
struct MotionTemplateLibrary: Equatable, Sendable {
    let builtInRoot: URL
    let userRoot: URL
    /// The user's own templates first, then the bundled ones.
    let templates: [MotionTemplate]
    private let userIDs: Set<String>

    init(builtInRoot: URL, userRoot: URL, builtIn: [MotionTemplate], user: [MotionTemplate]) {
        self.builtInRoot = builtInRoot
        self.userRoot = userRoot
        templates = user + builtIn
        userIDs = Set(user.map(\.id))
    }

    func isUserTemplate(_ template: MotionTemplate) -> Bool {
        userIDs.contains(template.id)
    }

    func template(id: String) -> MotionTemplate? {
        templates.first { $0.id == id }
    }

    func root(for template: MotionTemplate) -> URL {
        isUserTemplate(template) ? userRoot : builtInRoot
    }

    func pageURL(for template: MotionTemplate) -> URL {
        root(for: template).appendingPathComponent(template.path)
    }

    func thumbnailURL(for template: MotionTemplate) -> URL {
        root(for: template).appendingPathComponent("thumbnails/\(template.id).jpg")
    }

    func replacingUserTemplates(_ user: [MotionTemplate]) -> MotionTemplateLibrary {
        MotionTemplateLibrary(
            builtInRoot: builtInRoot,
            userRoot: userRoot,
            builtIn: templates.filter { !userIDs.contains($0.id) },
            user: user
        )
    }

    @concurrent
    static func load(userStore: UserTemplateStore) async throws -> MotionTemplateLibrary {
        guard let root = BundledResource.url("Templates") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let catalog = try Data(contentsOf: root.appendingPathComponent("catalog.json"))
        let builtIn = try JSONDecoder().decode([MotionTemplate].self, from: catalog)
        let user = try await userStore.templates()
        return MotionTemplateLibrary(builtInRoot: root, userRoot: userStore.root, builtIn: builtIn, user: user.templates)
    }

    @concurrent
    static func thumbnail(at url: URL) async -> CGImage? {
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, options)
    }
}

/// The one owner of the loaded template library, shared by the Templates tab, Profiles and the agent.
@Observable
@MainActor
final class MotionTemplateCatalog {
    static let shared = MotionTemplateCatalog()

    private(set) var library: MotionTemplateLibrary?
    private(set) var loadFailed = false

    @ObservationIgnored private let userStore: UserTemplateStore
    @ObservationIgnored private var loading: Task<MotionTemplateLibrary, Error>?
    @ObservationIgnored private var appliedRevision = 0
    @ObservationIgnored private var thumbnailRenders: [String: Task<CGImage?, Never>] = [:]
    private static let thumbnailGate = AsyncSemaphore(value: 2)
    private nonisolated static let thumbnailWidth = 480

    init(userStore: UserTemplateStore = UserTemplateStore(root: UserTemplateStore.defaultRoot)) {
        self.userStore = userStore
    }

    @discardableResult
    func load() async throws -> MotionTemplateLibrary {
        if let library { return library }
        let task: Task<MotionTemplateLibrary, Error>
        if let loading {
            task = loading
        } else {
            task = Task { [userStore] in try await MotionTemplateLibrary.load(userStore: userStore) }
            loading = task
        }
        do {
            let loaded = try await task.value
            loadFailed = false
            if library == nil { library = loaded }
            return library ?? loaded
        } catch {
            loading = nil
            loadFailed = true
            throw error
        }
    }

    /// For views: a failure is shown through `loadFailed` and logged.
    func loadForDisplay() async {
        do {
            try await load()
        } catch {
            Log.app.error("template catalog failed to load: \(Log.detail(error))")
        }
    }

    /// Copies an HTML file, or a folder holding one, into the user's own templates.
    func importTemplate(from source: URL, name: String? = nil, description: String = "") async throws -> MotionTemplate {
        try await load()
        let result = try await userStore.importTemplate(from: source, name: name, description: description)
        apply(result.list)
        return result.template
    }

    /// Renames one of the user's own templates and sets when it should be used.
    func updateUserTemplate(id: String, name: String, description: String) async throws -> MotionTemplate {
        try await load()
        let list = try await userStore.updateDetails(id: id, name: name, description: description)
        apply(list)
        guard let template = list.templates.first(where: { $0.id == id }) else { throw UserTemplateStore.ImportError.missing }
        return template
    }

    /// Deletes Videro's copy of one of the user's own templates; the file they imported from is untouched.
    func removeUserTemplate(id: String) async throws {
        try await load()
        apply(try await userStore.remove(id: id))
    }

    /// The template's saved thumbnail; one of the user's own gets rendered and saved the first time it is asked for.
    func thumbnail(for template: MotionTemplate, in library: MotionTemplateLibrary) async -> CGImage? {
        let url = library.thumbnailURL(for: template)
        if let image = await MotionTemplateLibrary.thumbnail(at: url) { return image }
        guard library.isUserTemplate(template) else { return nil }
        if let render = thumbnailRenders[template.id] { return await render.value }
        let page = library.pageURL(for: template)
        let render = Task { await Self.renderThumbnail(page: page, to: url, templateId: template.id) }
        thumbnailRenders[template.id] = render
        let image = await render.value
        thumbnailRenders[template.id] = nil
        return image
    }

    private static func renderThumbnail(page: URL, to url: URL, templateId: String) async -> CGImage? {
        do {
            let html = try await TemplatePageFile.read(page)
            try await thumbnailGate.wait()
            let frame: CGImage?
            do {
                frame = try await TemplateVideoGenerator.frames(page: html, fileURL: page, at: [TemplatePage(html: html).durationSeconds / 2]).first
                await thumbnailGate.signal()
            } catch {
                await thumbnailGate.signal()
                throw error
            }
            guard let frame else { return nil }
            return try await saveThumbnail(frame, to: url)
        } catch {
            Log.app.error("template thumbnail failed id=\(templateId): \(Log.detail(error))")
            return nil
        }
    }

    @concurrent
    private static func saveThumbnail(_ frame: CGImage, to url: URL) async throws -> CGImage {
        let width = min(thumbnailWidth, frame.width)
        let height = max(1, frame.height * width / max(frame.width, 1))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw CocoaError(.fileWriteUnknown) }
        context.interpolationQuality = .high
        context.draw(frame, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage(), let data = ImageEncoder.encodeJPEG(image, quality: 0.7) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        return image
    }

    private func apply(_ list: UserTemplateStore.List) {
        guard list.revision > appliedRevision, let library else { return }
        appliedRevision = list.revision
        self.library = library.replacingUserTemplates(list.templates)
    }
}

/// The user's own templates: one folder each under `root`, listed in `root/catalog.json`.
actor UserTemplateStore {
    struct List: Sendable {
        let templates: [MotionTemplate]
        /// Increases with every change, so a stale list never replaces a newer one.
        let revision: Int
    }

    enum ImportError: LocalizedError {
        case notHTML
        case noEntryPage
        case missing

        var errorDescription: String? {
            switch self {
            case .notHTML: "Choose an HTML file or a folder that holds one."
            case .noEntryPage: "This folder needs an index.html, or exactly one HTML file."
            case .missing: "This template is no longer in your library."
            }
        }
    }

    static var defaultRoot: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Videro/Templates", isDirectory: true)
    }

    nonisolated let root: URL
    private var revision = 0

    init(root: URL) {
        self.root = root
    }

    func templates() throws -> List {
        List(templates: try readCatalog(), revision: revision)
    }

    func importTemplate(from source: URL, name: String? = nil, description: String = "") throws -> (template: MotionTemplate, list: List) {
        let fileManager = FileManager.default
        let isFolder = try source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        let entry = try isFolder ? entryPage(in: source) : source
        guard entry.pathExtension.lowercased() == "html" else { throw ImportError.notHTML }

        let id = "user-\(UUID().uuidString.lowercased())"
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let staging = root.appendingPathComponent(".import-\(id)", isDirectory: true)
        defer { try? fileManager.removeItem(at: staging) }
        if isFolder {
            try fileManager.copyItem(at: source, to: staging)
        } else {
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: false)
            try fileManager.copyItem(at: source, to: staging.appendingPathComponent(source.lastPathComponent))
        }

        let page = TemplatePage(html: try String(contentsOf: staging.appendingPathComponent(entry.lastPathComponent), encoding: .utf8))
        let template = MotionTemplate(
            id: id,
            name: name ?? (isFolder ? source : entry).deletingPathExtension().lastPathComponent,
            path: "\(id)/\(entry.lastPathComponent)",
            description: description,
            technical: MotionTemplate.Technical(width: page.width, height: page.height)
        )
        let destination = root.appendingPathComponent(id, isDirectory: true)
        try fileManager.moveItem(at: staging, to: destination)
        do {
            try writeCatalog(try readCatalog() + [template])
        } catch {
            try? fileManager.removeItem(at: destination)
            throw error
        }
        revision += 1
        return (template, List(templates: try readCatalog(), revision: revision))
    }

    func updateDetails(id: String, name: String, description: String) throws -> List {
        var templates = try readCatalog()
        guard let index = templates.firstIndex(where: { $0.id == id }) else { throw ImportError.missing }
        let current = templates[index]
        templates[index] = MotionTemplate(
            id: current.id, name: name, path: current.path, description: description, technical: current.technical
        )
        try writeCatalog(templates)
        revision += 1
        return List(templates: templates, revision: revision)
    }

    func remove(id: String) throws -> List {
        let remaining = try readCatalog().filter { $0.id != id }
        try writeCatalog(remaining)
        revision += 1
        try? FileManager.default.removeItem(at: root.appendingPathComponent("thumbnails/\(id).jpg"))
        do {
            try FileManager.default.removeItem(at: root.appendingPathComponent(id, isDirectory: true))
        } catch {
            Log.app.error("user template folder was not removed id=\(id): \(Log.detail(error))")
        }
        return List(templates: remaining, revision: revision)
    }

    private func entryPage(in folder: URL) throws -> URL {
        let index = folder.appendingPathComponent("index.html")
        if FileManager.default.fileExists(atPath: index.path) { return index }
        let pages = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "html" }
        guard pages.count == 1 else { throw ImportError.noEntryPage }
        return pages[0]
    }

    private var catalogURL: URL { root.appendingPathComponent("catalog.json") }

    private func readCatalog() throws -> [MotionTemplate] {
        guard FileManager.default.fileExists(atPath: catalogURL.path) else { return [] }
        return try JSONDecoder().decode([MotionTemplate].self, from: Data(contentsOf: catalogURL))
    }

    private func writeCatalog(_ templates: [MotionTemplate]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(templates).write(to: catalogURL, options: .atomic)
    }
}
