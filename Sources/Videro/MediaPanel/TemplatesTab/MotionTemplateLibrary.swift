import CoreGraphics
import Foundation
import ImageIO

struct MotionTemplate: Decodable, Identifiable, Equatable, Sendable {
    struct Technical: Decodable, Equatable, Sendable {
        let width: Int
        let height: Int
    }

    let id: String
    let name: String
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

struct MotionTemplateLibrary: Equatable, Sendable {
    let root: URL
    let templates: [MotionTemplate]

    func pageURL(for template: MotionTemplate) -> URL {
        root.appendingPathComponent(template.path)
    }

    func thumbnailURL(for template: MotionTemplate) -> URL {
        root.appendingPathComponent("thumbnails/\(template.id).jpg")
    }

    @concurrent
    static func load() async throws -> MotionTemplateLibrary {
        guard let root = BundledResource.url("Templates") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let catalog = try Data(contentsOf: root.appendingPathComponent("catalog.json"))
        return MotionTemplateLibrary(
            root: root,
            templates: try JSONDecoder().decode([MotionTemplate].self, from: catalog)
        )
    }

    @concurrent
    static func thumbnail(at url: URL) async -> CGImage? {
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, options)
    }
}
