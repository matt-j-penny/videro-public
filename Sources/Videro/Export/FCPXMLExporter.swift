import AppKit
import CoreText
import Foundation

/// Writes VideroCore's FCPXML document with the Mac's source timecodes and font names.
enum FCPXMLExporter {
    static func export(timeline: Timeline, resolver: MediaResolver,
                       resolveTimeline: @escaping @Sendable (String) -> Timeline? = { _ in nil },
                       version: FCPXMLVersion = .default, target: FCPXMLTarget = .default,
                       outputURL: URL) async throws {
        let mediaRefs = FCPXMLDocument.timecodeMediaRefs(timeline: timeline, resolveTimeline: resolveTimeline)
        let timecodes = await SourceTimingReader.timecodes(mediaRefs: mediaRefs, urls: resolver.expectedURLMap())
        let xml = render(timeline: timeline, resolver: resolver, resolveTimeline: resolveTimeline,
                         version: version, target: target, startTimecodes: timecodes)
        guard let data = xml.data(using: .utf8) else { throw ExportError.xmlEncodingFailed }
        try data.write(to: outputURL)
    }

    /// Renders with injectable source timecodes for deterministic tests.
    static func render(timeline: Timeline, resolver: MediaResolver,
                       resolveTimeline: @escaping (String) -> Timeline? = { _ in nil },
                       version: FCPXMLVersion = .default,
                       target: FCPXMLTarget = .default, startTimecodes: [String: SourceTimecode] = [:]) -> String {
        FCPXMLDocument.render(
            timeline: timeline, media: resolver.exportMediaLibrary(), resolveTimeline: resolveTimeline,
            version: version, target: target, startTimecodes: startTimecodes, fontName: fontName(for:)
        )
    }

    private static func fontName(for style: TextStyle) -> FCPXMLFontName {
        let font = style.resolvedFont(size: CGFloat(style.fontSize))
        let traits = CTFontGetSymbolicTraits(font as CTFont)
        let matchesRequestedTraits = traits.contains(.traitBold) == style.isBold && traits.contains(.traitItalic) == style.isItalic
        let face = matchesRequestedTraits ? font.fontDescriptor.object(forKey: .face) as? String : nil
        return FCPXMLFontName(family: font.familyName, face: face)
    }
}

extension MediaResolver {
    func exportMediaLibrary() -> ExportMediaLibrary {
        ExportMediaLibrary(manifest: manifestSnapshot()) { resolveURL(for: $0.id) }
    }
}
