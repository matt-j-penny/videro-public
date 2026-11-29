import Foundation

public struct ToolError: Error, Sendable {
    public let message: String
    /// Why the editor refused the edit, for the person watching; the agent gets `message`.
    public let notice: String?

    public init(_ message: String, notice: String? = nil) {
        self.message = message
        self.notice = notice
    }
}

public struct ToolResult: Sendable {
    public enum Block: Sendable {
        case text(String)
        case image(base64: String, mediaType: String)
    }

    public let content: [Block]
    public let isError: Bool

    public init(content: [Block], isError: Bool) {
        self.content = content
        self.isError = isError
    }

    public static func ok(_ text: String) -> ToolResult {
        ToolResult(content: [.text(text)], isError: false)
    }

    public static func error(_ message: String) -> ToolResult {
        ToolResult(content: [.text(message)], isError: true)
    }
}

extension ToolResult.Block: Codable {
    private enum Kind: String, Codable { case text, image }
    private enum CodingKeys: String, CodingKey { case kind, text, base64, mediaType }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(Kind.self, forKey: .kind) {
        case .text:
            self = .text(try c.decode(String.self, forKey: .text))
        case .image:
            self = .image(
                base64: try c.decode(String.self, forKey: .base64),
                mediaType: try c.decode(String.self, forKey: .mediaType)
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .text(let s):
            try c.encode(Kind.text, forKey: .kind)
            try c.encode(s, forKey: .text)
        case .image(let base64, let mediaType):
            try c.encode(Kind.image, forKey: .kind)
            try c.encode(base64, forKey: .base64)
            try c.encode(mediaType, forKey: .mediaType)
        }
    }
}
