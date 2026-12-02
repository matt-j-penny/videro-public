import Foundation

/// manage_clip_links: link or unlink clips without moving them.
public enum LinkTools {
    private struct Input: DecodableToolArgs {
        enum Action: String, Decodable {
            case link
            case unlink
        }

        let action: Action
        let clipIds: [String]
        static let allowedKeys: Set<String> = ["action", "clipIds"]
    }

    public static func manageClipLinks(_ project: AgentProjectState, _ args: [String: Any]) throws -> AgentEdit {
        let input: Input = try decodeToolArgs(args, path: "manage_clip_links")
        guard !input.clipIds.isEmpty else { throw ToolError("manage_clip_links.clipIds must be a non-empty array") }
        for (index, id) in input.clipIds.enumerated() {
            guard !id.isEmpty else { throw ToolError("manage_clip_links.clipIds[\(index)] must be a non-empty clip ID") }
            guard project.timeline.clip(id: id) != nil else { throw ToolError("Clip not found: \(id)") }
        }
        var next = project.timeline
        switch input.action {
        case .link:
            guard let targets = next.linkClips(ids: Set(input.clipIds)) else {
                throw ToolError("Link requires at least two clips of different media types that are not already one link group")
            }
            return AgentEdit(actionName: "Link", timeline: next, touched: Array(targets))
        case .unlink:
            let targets = next.unlinkClips(ids: Set(input.clipIds))
            guard !targets.isEmpty else { throw ToolError("None of the provided clips is linked") }
            return AgentEdit(actionName: "Unlink", timeline: next, touched: Array(targets))
        }
    }
}
