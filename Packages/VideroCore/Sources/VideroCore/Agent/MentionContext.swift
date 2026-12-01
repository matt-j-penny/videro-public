import Foundation

/// A bundled HyperFrames motion template mentioned in a chat message.
public struct AgentMotionTemplateMention: Hashable, Codable, Sendable {
    public let id: String
    public let name: String
    public let htmlPath: String

    public init(id: String, name: String, htmlPath: String) {
        self.id = id
        self.name = name
        self.htmlPath = htmlPath
    }

    /// The @token a message carries for this template.
    public var displayName: String { id }
}

/// The context block sent with a chat message that mentions assets, clips, ranges or templates.
public enum MentionContext {
    /// Whether the message text still carries the mention's @token.
    public static func isReferenced(_ displayName: String, in text: String) -> Bool {
        text.contains("@\(displayName)")
    }

    public static func entry(for template: AgentMotionTemplateMention) -> [String: Any] {
        [
            "mention": "@\(template.displayName)",
            "kind": "motionTemplate",
            "templateId": template.id,
            "name": template.name,
            "htmlPath": template.htmlPath,
        ]
    }

    public static func notes(referencesClips: Bool, referencesRanges: Bool, referencesTemplates: Bool) -> [String] {
        var notes: [String] = []
        if referencesClips {
            notes.append("Entries with \"clipId\" refer to timeline clips; use clipId for timeline edits and pass it to inspect_media when inspecting visible source media.")
        }
        if referencesRanges {
            notes.append("Entries with \"timelineRange\" refer to selected timeline time spans; their frame ranges are half-open: startFrame inclusive, endFrame exclusive.")
        }
        if referencesTemplates {
            notes.append("Entries with \"motionTemplate\" are HyperFrames HTML motion templates; read htmlPath for the source. catalog.json at the root of the template's library describes each template; a templateId starting with user- is one the user added themselves. A htmlPath under registry/ comes from the HyperFrames registry: its folder holds registry-item.json with the editable variables, TEMPLATE.md editing rules when present, and, when htmlPath is a bundled index.html, the original sub-composition sources.")
        }
        return notes
    }

    /// Frozen at send time so the cached prompt prefix stays byte-stable.
    public static func hint(entries: [[String: Any]], notes: [String]) -> String {
        let json = agentJSONString(entries) ?? "[]"
        let suffix = notes.isEmpty ? "" : " " + notes.joined(separator: " ")
        return "Referenced assets and timeline context in this message: \(json).\(suffix)"
    }
}
