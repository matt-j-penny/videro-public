import Foundation

/// What Videro reads from a HyperFrames template page: its canvas, length, sound effects and library template.
public struct TemplatePage: Sendable, Equatable {
    /// One `<audio>` element the composition plays.
    public struct Sound: Sendable, Equatable {
        /// Relative to the page, as the page wrote it.
        public let source: String
        public let startSeconds: Double
        /// Nil plays the file to its end.
        public let durationSeconds: Double?
        /// Linear gain, as HTML audio volume.
        public let volume: Double

        public init(source: String, startSeconds: Double, durationSeconds: Double?, volume: Double) {
            self.source = source
            self.startSeconds = startSeconds
            self.durationSeconds = durationSeconds
            self.volume = volume
        }
    }

    public static let defaultWidth = 1920
    public static let defaultHeight = 1080
    public static let defaultDurationSeconds = 5.0
    public static let defaultFPS = 30
    static let templateMetaName = "videro-template"
    /// Library templates stand in for the user's footage with placeholder media named like this. On the timeline
    /// the footage is the clips beneath, so such a page is an overlay: placeholders and backdrop are left out.
    public static let footagePlaceholderMarker = "placeholder"

    public let html: String
    public let width: Int
    public let height: Int
    public let durationSeconds: Double
    public let fps: Int
    public let sounds: [Sound]
    /// The library template the page came from, so its scripts and assets resolve against that template's folder.
    public let templateId: String?

    public var isOverlay: Bool { html.contains(Self.footagePlaceholderMarker) }

    public init(html: String) {
        self.html = html
        let root = Self.compositionRoot(in: html)
        width = root.flatMap { Self.positive(Self.attribute("data-width", in: $0)).map { Int($0) } }
            ?? Self.positive(html.firstMatch(of: /data-width="(\d+)"/).map { String($0.1) }).map { Int($0) }
            ?? Self.defaultWidth
        height = root.flatMap { Self.positive(Self.attribute("data-height", in: $0)).map { Int($0) } }
            ?? Self.positive(html.firstMatch(of: /data-height="(\d+)"/).map { String($0.1) }).map { Int($0) }
            ?? Self.defaultHeight
        durationSeconds = root.flatMap { Self.positive(Self.attribute("data-duration", in: $0)) } ?? Self.defaultDurationSeconds
        fps = root.flatMap { Self.positive(Self.attribute("data-fps", in: $0)).map { Int($0.rounded()) } } ?? Self.defaultFPS
        sounds = html.matches(of: /<audio\b[^>]*>/.ignoresCase()).compactMap { match in
            let tag = String(match.output)
            guard let source = Self.attribute("src", in: tag), !source.isEmpty,
                  !source.contains(Self.footagePlaceholderMarker) else { return nil }
            let volume = Self.attribute("data-volume", in: tag).flatMap(Double.init) ?? 1
            return Sound(
                source: source,
                startSeconds: max(0, Self.attribute("data-start", in: tag).flatMap(Double.init) ?? 0),
                durationSeconds: Self.positive(Self.attribute("data-duration", in: tag)),
                volume: volume.isFinite ? min(max(volume, 0), 1) : 1
            )
        }
        templateId = html.firstMatch(of: /<meta\s+name="videro-template"\s+content="([^"]*)"\s*\/?>/)
            .map { String($0.1) }
            .flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The page tagged with `templateId`, replacing any earlier tag.
    public static func tagging(_ html: String, templateId: String) -> String {
        let tag = #"<meta name="\#(templateMetaName)" content="\#(templateId)">"#
        if let existing = html.firstMatch(of: /<meta\s+name="videro-template"\s+content="[^"]*"\s*\/?>/) {
            return html.replacingCharacters(in: existing.range, with: tag)
        }
        if let head = html.firstMatch(of: /<head\b[^>]*>/.ignoresCase()) {
            return html.replacingCharacters(in: head.range.upperBound..<head.range.upperBound, with: "\n" + tag)
        }
        return tag + "\n" + html
    }

    /// The opening tag of the root composition: the first element with `data-composition-id`.
    private static func compositionRoot(in html: String) -> String? {
        html.firstMatch(of: /<[a-zA-Z][^>]*\bdata-composition-id\b[^>]*>/).map { String($0.output) }
    }

    static func attribute(_ name: String, in tag: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: name)
        guard let regex = try? Regex(#"(?:\s|^)\#(escaped)\s*=\s*(?:"([^"]*)"|'([^']*)')"#).ignoresCase(),
              let match = tag.firstMatch(of: regex) else { return nil }
        let value = (match.output[1].substring ?? match.output[2].substring).map(String.init)
        return value?.trimmingCharacters(in: .whitespaces)
    }

    private static func positive(_ text: String?) -> Double? {
        guard let value = text.flatMap(Double.init), value.isFinite, value > 0 else { return nil }
        return value
    }
}
