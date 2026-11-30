import Foundation

/// Writes VideroCore's XMEML document with the Mac's source timecodes.
enum XMLExporter {
    static func export(timeline: Timeline, resolver: MediaResolver,
                       resolveTimeline: @escaping @Sendable (String) -> Timeline? = { _ in nil },
                       outputURL: URL) async throws {
        let mediaRefs = XMEMLDocument.timecodeMediaRefs(timeline: timeline, resolveTimeline: resolveTimeline)
        let timecodes = await SourceTimingReader.timecodes(mediaRefs: mediaRefs, urls: resolver.expectedURLMap())
        let xml = XMEMLDocument.render(timeline: timeline, media: resolver.exportMediaLibrary(),
                                       resolveTimeline: resolveTimeline, startFrameCache: timecodes)
        guard let data = xml.data(using: .utf8) else { throw ExportError.xmlEncodingFailed }
        try data.write(to: outputURL)
    }
}
