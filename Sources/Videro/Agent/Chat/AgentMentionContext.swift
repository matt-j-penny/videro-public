import Foundation

enum AgentMentionContext {
    struct InlinedMentions {
        var blocks: [AgentRequestBlock] = []
        var inlinedIds: Set<String> = []
        var failures: [String: String] = [:]  // mediaRef -> reason
    }

    static func referencedMentions(_ mentions: [AgentMention], in text: String) -> [AgentMention] {
        mentions.filter { MentionContext.isReferenced($0.displayName, in: text) }
    }

    @MainActor
    static func hint(_ mentions: [AgentMention], editor: EditorViewModel?) -> String {
        MentionContext.hint(
            entries: mentionEntries(mentions, editor: editor),
            notes: MentionContext.notes(
                referencesClips: mentions.contains { $0.referencesTimelineClips },
                referencesRanges: mentions.contains { $0.referencesTimelineRange },
                referencesTemplates: mentions.contains { $0.motionTemplate != nil }
            )
        )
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
        mentions.map { mention in
            if let template = mention.motionTemplate {
                return MentionContext.entry(for: template)
            }
            var entry: [String: Any] = [
                "mention": "@\(mention.displayName)",
            ]
            if let timelineRange = mention.timelineRange {
                entry["kind"] = "timelineRange"
                entry["timelineRange"] = timelineRange.summary
                return entry
            }

            entry["kind"] = mention.clipId == nil ? "mediaAsset" : "timelineClip"
            if let mediaRef = mention.mediaRef {
                entry["mediaRef"] = mediaRef
            }
            if let type = mention.type { entry["type"] = type.rawValue }
            if let clipId = mention.clipId {
                entry["clipId"] = clipId
                entry["clip"] = clipSummary(for: clipId, editor: editor)
            }
            return entry
        }
    }

    @MainActor
    private static func clipSummary(for clipId: String, editor: EditorViewModel?) -> [String: Any] {
        guard let editor else {
            return ["clipId": clipId, "error": "editor unavailable"]
        }
        guard let loc = editor.findClip(id: clipId) else {
            return ["clipId": clipId, "error": "clip not found"]
        }
        let track = editor.timeline.tracks[loc.trackIndex]
        let clip = track.clips[loc.clipIndex]
        return [
            "clipId": clip.id,
            "mediaRef": clip.mediaRef,
            "mediaType": clip.mediaType.rawValue,
            "sourceClipType": clip.sourceClipType.rawValue,
            "label": editor.clipDisplayLabel(for: clip),
            "trackIndex": loc.trackIndex,
            "trackType": track.type.rawValue,
            "startFrame": clip.startFrame,
            "endFrame": clip.endFrame,
            "durationFrames": clip.durationFrames,
            "trimStartFrame": clip.trimStartFrame,
            "trimEndFrame": clip.trimEndFrame,
            "speed": clip.speed,
        ]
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
