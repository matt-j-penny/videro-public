import Foundation

/// UUID ids are shortened to unique prefixes when output; full ids and prefixes are accepted as input.
public enum AgentIds {
    private static let idPrefixFloor = 8

    private static let scalarIdKeys: Set<String> = [
        "clipId", "sourceClipId", "referenceClipId", "targetClipId",
        "mediaRef", "startFrameMediaRef", "endFrameMediaRef",
        "sourceVideoMediaRef", "videoSourceMediaRef", "sourceMediaRef", "subtitleMediaRef",
        "captionGroupId", "timelineId", "trackId", "item", "from", "reference",
        "groupId", "memberId", "markerId",
    ]
    private static let arrayIdKeys: Set<String> = [
        "clipIds", "targetClipIds", "items", "ids", "deletes", "timelineIds",
        "referenceMediaRefs", "referenceImageMediaRefs",
        "referenceVideoMediaRefs", "referenceAudioMediaRefs",
    ]

    /// Every id the agent can see in the project.
    public static func universe(_ project: AgentProjectState) -> Set<String> {
        var ids = Set<String>()
        for timeline in project.timelines { ids.insert(timeline.id) }
        for track in project.timeline.tracks {
            ids.insert(track.id)
            for clip in track.clips {
                ids.insert(clip.id)
                if let captionGroupId = clip.captionGroupId { ids.insert(captionGroupId) }
                if let linkGroupId = clip.linkGroupId { ids.insert(linkGroupId) }
            }
        }
        for marker in project.timeline.markers { ids.insert(marker.id) }
        ids.formUnion(project.media.map(\.id))
        for group in project.multicamGroups {
            ids.insert(group.id)
            for member in group.members { ids.insert(member.id) }
        }
        return ids
    }

    public static func shortening(_ result: ToolResult, universe: Set<String>) -> ToolResult {
        let map = shortIdMap(universe)
        guard !map.isEmpty else { return result }
        // A UUID right after "/" is part of a file path and stays whole.
        let uuidRegex = /\/?[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}/
        let content = result.content.map { block -> ToolResult.Block in
            guard case .text(let s) = block else { return block }
            return .text(s.replacing(uuidRegex) { match in
                let text = String(match.output)
                return text.hasPrefix("/") ? text : map[text] ?? text
            })
        }
        return ToolResult(content: content, isError: result.isError)
    }

    /// Maps each id to its shortest prefix (≥ idPrefixFloor) that no other id shares. O(n log n)
    public static func shortIdMap(_ ids: Set<String>) -> [String: String] {
        let sorted = ids.sorted()
        var out: [String: String] = [:]
        for (i, id) in sorted.enumerated() {
            var sharedLen = 0
            if i > 0 { sharedLen = max(sharedLen, commonPrefixLength(id, sorted[i - 1])) }
            if i < sorted.count - 1 { sharedLen = max(sharedLen, commonPrefixLength(id, sorted[i + 1])) }
            let len = min(id.count, max(idPrefixFloor, sharedLen + 1))
            out[id] = String(id.prefix(len))
        }
        return out
    }

    private static func commonPrefixLength(_ a: String, _ b: String) -> Int {
        var count = 0
        var i = a.startIndex
        var j = b.startIndex
        while i < a.endIndex, j < b.endIndex, a[i] == b[j] {
            count += 1
            i = a.index(after: i)
            j = b.index(after: j)
        }
        return count
    }

    /// Expands id-prefix arguments back to full ids before a tool runs. Throws on an ambiguous prefix;
    /// leaves unknown values untouched so the tool emits its own not-found error.
    public static func expandingPrefixes(in args: [String: Any], universe: Set<String>) throws -> [String: Any] {
        try expand(args, universe: universe) as? [String: Any] ?? args
    }

    private static func expand(_ value: Any, universe: Set<String>) throws -> Any {
        if let dict = value as? [String: Any] {
            var out = dict
            for (key, v) in dict {
                if scalarIdKeys.contains(key), let s = v as? String {
                    out[key] = try expandOne(s, universe: universe)
                } else if arrayIdKeys.contains(key), let arr = v as? [Any] {
                    out[key] = try arr.map { try ($0 as? String).map { try expandOne($0, universe: universe) } ?? $0 }
                } else {
                    out[key] = try expand(v, universe: universe)
                }
            }
            return out
        }
        if let arr = value as? [Any] { return try arr.map { try expand($0, universe: universe) } }
        return value
    }

    private static func expandOne(_ ref: String, universe: Set<String>) throws -> String {
        if universe.contains(ref) { return ref }
        guard ref.count >= idPrefixFloor else { return ref }
        let matches = universe.filter { $0.hasPrefix(ref) }
        if matches.count == 1 { return matches.first! }
        if matches.count > 1 {
            throw ToolError("Ambiguous id '\(ref)' matches \(matches.count) items; re-read with get_timeline or get_media for current ids.")
        }
        return ref
    }
}
