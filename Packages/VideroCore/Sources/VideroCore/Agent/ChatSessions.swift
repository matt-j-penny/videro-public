import Foundation

public struct AgentMention: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public let displayName: String
    public let mediaRef: String?
    public let type: ClipType?
    public let clipId: String?
    public let timelineRange: AgentTimelineRangeMention?
    public let motionTemplate: AgentMotionTemplateMention?
    public private(set) var file: AgentFileMention? = nil

    public var referencesTimelineClips: Bool { clipId != nil }
    public var referencesTimelineRange: Bool { timelineRange != nil }
    public var referencesTimelineContext: Bool { referencesTimelineClips || referencesTimelineRange }

    public init(id: UUID = UUID(), displayName: String, mediaRef: String, type: ClipType, clipId: String? = nil) {
        self.id = id
        self.displayName = displayName
        self.mediaRef = mediaRef
        self.type = type
        self.clipId = clipId
        self.timelineRange = nil
        self.motionTemplate = nil
    }

    public init(id: UUID = UUID(), displayName: String, timelineRange: AgentTimelineRangeMention) {
        self.id = id
        self.displayName = displayName
        self.mediaRef = nil
        self.type = nil
        self.clipId = nil
        self.timelineRange = timelineRange
        self.motionTemplate = nil
    }

    public init(id: UUID = UUID(), motionTemplate: AgentMotionTemplateMention) {
        self.id = id
        self.displayName = motionTemplate.displayName
        self.mediaRef = nil
        self.type = nil
        self.clipId = nil
        self.timelineRange = nil
        self.motionTemplate = motionTemplate
    }

    public init(id: UUID = UUID(), displayName: String, file: AgentFileMention) {
        self.id = id
        self.displayName = displayName
        self.mediaRef = nil
        self.type = nil
        self.clipId = nil
        self.timelineRange = nil
        self.motionTemplate = nil
        self.file = file
    }

    public static func makeDisplayName(from raw: String) -> String {
        var result = ""
        var lastWasDash = false
        for ch in raw {
            if ch.isWhitespace || ch == "-" {
                if !lastWasDash { result.append("-") }
                lastWasDash = true
            } else {
                result.append(ch)
                lastWasDash = false
            }
        }
        return result.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }
}

public struct AgentTimelineRangeMention: Hashable, Codable, Sendable {
    public let startFrame: Int
    public let endFrame: Int
    public let durationFrames: Int
    public let fps: Int
    public let startTimecode: String
    public let endTimecode: String
    public let durationTimecode: String
    public let rangeSemantics: String

    public init(startFrame: Int, endFrame: Int, fps: Int) {
        let duration = max(0, endFrame - startFrame)
        self.startFrame = startFrame
        self.endFrame = endFrame
        self.durationFrames = duration
        self.fps = fps
        self.startTimecode = formatTimecode(frame: startFrame, fps: fps)
        self.endTimecode = formatTimecode(frame: endFrame, fps: fps)
        self.durationTimecode = formatTimecode(frame: duration, fps: fps)
        self.rangeSemantics = "startInclusiveEndExclusive"
    }

    public var summary: [String: Any] {
        [
            "startFrame": startFrame,
            "endFrame": endFrame,
            "durationFrames": durationFrames,
            "fps": fps,
            "startTimecode": startTimecode,
            "endTimecode": endTimecode,
            "durationTimecode": durationTimecode,
            "rangeSemantics": rangeSemantics,
        ]
    }
}

public struct AgentMessage: Identifiable, Codable, Sendable {
    public enum Role: String, Codable, Sendable { case user, assistant, system }
    public let id: UUID
    public let role: Role
    public var blocks: [AgentContentBlock]
    public var mentions: [AgentMention]
    public var contextHint: String?

    public init(id: UUID = UUID(), role: Role, blocks: [AgentContentBlock], mentions: [AgentMention] = [], contextHint: String? = nil) {
        self.id = id
        self.role = role
        self.blocks = blocks
        self.mentions = mentions
        self.contextHint = contextHint
    }
}

public enum AgentContentBlock: Codable, Sendable {
    case thinking(text: String, signature: String)
    case redactedThinking(data: String)
    case openAIReasoning(
        summary: String,
        encryptedContent: String,
        itemID: String?,
        model: String
    )
    case text(String)
    case toolUse(id: String, name: String, inputJSON: String)
    case toolResult(toolUseId: String, content: [ToolResult.Block], isError: Bool)

    private enum Kind: String, Codable {
        case thinking, redactedThinking, openAIReasoning, text, toolUse, toolResult
    }
    private enum CodingKeys: String, CodingKey {
        case kind, text, signature, data, id, name, input, toolUseId, content, isError
        case summary, encryptedContent, itemID, model
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(Kind.self, forKey: .kind) {
        case .thinking:
            self = .thinking(
                text: try c.decode(String.self, forKey: .text),
                signature: try c.decode(String.self, forKey: .signature)
            )
        case .redactedThinking:
            self = .redactedThinking(data: try c.decode(String.self, forKey: .data))
        case .openAIReasoning:
            self = .openAIReasoning(
                summary: try c.decode(String.self, forKey: .summary),
                encryptedContent: try c.decode(String.self, forKey: .encryptedContent),
                itemID: try c.decodeIfPresent(String.self, forKey: .itemID),
                model: try c.decode(String.self, forKey: .model)
            )
        case .text:
            self = .text(try c.decode(String.self, forKey: .text))
        case .toolUse:
            self = .toolUse(
                id: try c.decode(String.self, forKey: .id),
                name: try c.decode(String.self, forKey: .name),
                inputJSON: try c.decode(String.self, forKey: .input)
            )
        case .toolResult:
            self = .toolResult(
                toolUseId: try c.decode(String.self, forKey: .toolUseId),
                content: try c.decode([ToolResult.Block].self, forKey: .content),
                isError: try c.decode(Bool.self, forKey: .isError)
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .thinking(let text, let signature):
            try c.encode(Kind.thinking, forKey: .kind)
            try c.encode(text, forKey: .text)
            try c.encode(signature, forKey: .signature)
        case .redactedThinking(let data):
            try c.encode(Kind.redactedThinking, forKey: .kind)
            try c.encode(data, forKey: .data)
        case .openAIReasoning(let summary, let encryptedContent, let itemID, let model):
            try c.encode(Kind.openAIReasoning, forKey: .kind)
            try c.encode(summary, forKey: .summary)
            try c.encode(encryptedContent, forKey: .encryptedContent)
            try c.encodeIfPresent(itemID, forKey: .itemID)
            try c.encode(model, forKey: .model)
        case .text(let s):
            try c.encode(Kind.text, forKey: .kind)
            try c.encode(s, forKey: .text)
        case .toolUse(let id, let name, let inputJSON):
            try c.encode(Kind.toolUse, forKey: .kind)
            try c.encode(id, forKey: .id)
            try c.encode(name, forKey: .name)
            try c.encode(inputJSON, forKey: .input)
        case .toolResult(let toolUseId, let content, let isError):
            try c.encode(Kind.toolResult, forKey: .kind)
            try c.encode(toolUseId, forKey: .toolUseId)
            try c.encode(content, forKey: .content)
            try c.encode(isError, forKey: .isError)
        }
    }
}

public struct ChatSession: Codable, Identifiable {
    public let id: UUID
    public var title: String
    public var updatedAt: Date
    public var messages: [AgentMessage]
    public var isOpen: Bool

    public init(id: UUID = UUID(), title: String = "New chat", messages: [AgentMessage] = [], isOpen: Bool = true) {
        self.id = id
        self.title = title
        self.updatedAt = Date()
        self.messages = messages
        self.isOpen = isOpen
    }

    private enum CodingKeys: String, CodingKey { case id, title, updatedAt, messages, isOpen }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.title = try c.decode(String.self, forKey: .title)
        self.updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        self.messages = try c.decode([AgentMessage].self, forKey: .messages)
        self.isOpen = try c.decodeIfPresent(Bool.self, forKey: .isOpen) ?? true
    }
}

extension ChatSession {
    public static let untitled = "New chat"

    /// A chat's title: the start of its first user message.
    public static func title(from message: AgentMessage) -> String {
        for block in message.blocks {
            if case let .text(s) = block {
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return String(trimmed.prefix(40)) }
            }
        }
        return untitled
    }
}

/// Chats saved in the project package as chat/<id>.json, read by both apps.
public enum ChatSessionStore {
    public static let dirName = "chat"

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    public static func load(from projectURL: URL?) -> [ChatSession] {
        guard let dir = projectURL?.appendingPathComponent(dirName, isDirectory: true),
              let urls = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        else { return [] }
        return urls.compactMap { url in
            guard url.pathExtension == "json",
                  let data = try? Data(contentsOf: url)
            else { return nil }
            return try? decoder.decode(ChatSession.self, from: data)
        }
    }

    public static func encodeSession(_ session: ChatSession) -> Data? {
        try? encoder.encode(session)
    }
}
