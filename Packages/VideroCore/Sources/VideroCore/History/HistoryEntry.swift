import Foundation

/// One line of a project's edit history log.
public struct HistoryEntry: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        /// The full state, written when the project opens in a state the log doesn't end on.
        case snapshot
        case edit
        case undo
        case redo
        /// A change that landed outside any undoable edit, such as finished generation or analysis.
        case change
        /// What someone asked the AI for.
        case request
    }

    public enum Author: String, Codable, Sendable {
        case manual
        case chat
        case mcp
    }

    public var seq: Int
    public var date: Date
    public var kind: Kind
    public var author: Author?
    /// The side chat conversation or MCP session.
    public var session: String?
    /// The MCP client's name, such as "claude-code".
    public var client: String?
    /// The undo action's name.
    public var action: String?
    public var tool: String?
    public var arguments: JSONValue?
    public var text: String?
    /// The timeline in front when the entry was made.
    public var timelineId: String?
    public var changes: [HistoryChange]?
    /// The snapshot file, relative to the log's folder.
    public var snapshot: String?
    /// The hash of the state after this entry.
    public var state: String?

    public init(seq: Int, date: Date, kind: Kind) {
        self.seq = seq
        self.date = date
        self.kind = kind
    }

    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
