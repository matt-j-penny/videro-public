import Foundation

enum AgentMentionContext {
    struct InlinedMentions {
        var blocks: [AgentRequestBlock] = []
        var inlinedIds: Set<String> = []
        var failures: [String: String] = [:]  // mediaRef -> reason
    }

    @MainActor
    static func hint(_ mentions: [AgentMention], editor: EditorViewModel?) -> String {
        MentionContext.hint(mentions, timeline: editor?.timeline) { editor?.clipDisplayLabel(for: $0) ?? $0.id }
    }

    /// Which mentioned images were actually attached this request
    static func inlineNote(for inlined: InlinedMentions) -> String? {
        var parts: [String] = []
        if !inlined.inlinedIds.isEmpty {
            parts.append("These mentioned images are attached inline as image blocks — do not call inspect_media for them: \(inlined.inlinedIds.sorted().joined(separator: ", ")).")
        }
        if !inlined.failures.isEmpty {
            let list = inlined.failures.sorted { $0.key < $1.key }.map { "\($0.key) (\($0.value))" }.joined(separator: ", ")
            parts.append("These images could not be attached; tell the user the image could not be read rather than describing it: \(list).")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    @MainActor
    static func mentionEntries(_ mentions: [AgentMention], editor: EditorViewModel?) -> [[String: Any]] {
        MentionContext.entries(mentions, timeline: editor?.timeline) { editor?.clipDisplayLabel(for: $0) ?? $0.id }
    }
}

extension MediaAsset {
    // Collapses spaces and hyphens so the inserted `@token` stays a single word.
    var mentionDisplayName: String {
        AgentMention.makeDisplayName(from: name)
    }
}

extension AgentTimelineRangeMention {
    init(range: TimelineRangeSelection, fps: Int) {
        let normalized = range.normalized
        self.init(startFrame: normalized.startFrame, endFrame: normalized.endFrame, fps: fps)
    }
}
