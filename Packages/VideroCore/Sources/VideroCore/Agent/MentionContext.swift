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

extension MentionContext {
    public static func referencedMentions(_ mentions: [AgentMention], in text: String) -> [AgentMention] {
        mentions.filter { isReferenced($0.displayName, in: text) }
    }

    /// The context block for a message's mentions; `label` names a clip the way the timeline shows it.
    public static func hint(_ mentions: [AgentMention], timeline: Timeline?, label: (Clip) -> String) -> String {
        hint(
            entries: entries(mentions, timeline: timeline, label: label),
            notes: notes(
                referencesClips: mentions.contains { $0.referencesTimelineClips },
                referencesRanges: mentions.contains { $0.referencesTimelineRange },
                referencesTemplates: mentions.contains { $0.motionTemplate != nil }
            )
        )
    }

    public static func entries(_ mentions: [AgentMention], timeline: Timeline?, label: (Clip) -> String) -> [[String: Any]] {
        mentions.map { mention in
            if let template = mention.motionTemplate {
                return entry(for: template)
            }
            var entry: [String: Any] = ["mention": "@\(mention.displayName)"]
            if let timelineRange = mention.timelineRange {
                entry["kind"] = "timelineRange"
                entry["timelineRange"] = timelineRange.summary
                return entry
            }
            entry["kind"] = mention.clipId == nil ? "mediaAsset" : "timelineClip"
            if let mediaRef = mention.mediaRef { entry["mediaRef"] = mediaRef }
            if let type = mention.type { entry["type"] = type.rawValue }
            if let clipId = mention.clipId {
                entry["clipId"] = clipId
                entry["clip"] = clipSummary(clipId, timeline: timeline, label: label)
            }
            return entry
        }
    }

    private static func clipSummary(_ clipId: String, timeline: Timeline?, label: (Clip) -> String) -> [String: Any] {
        guard let timeline else { return ["clipId": clipId, "error": "editor unavailable"] }
        guard let location = timeline.location(ofClip: clipId) else { return ["clipId": clipId, "error": "clip not found"] }
        let track = timeline.tracks[location.trackIndex]
        let clip = track.clips[location.clipIndex]
        return [
            "clipId": clip.id,
            "mediaRef": clip.mediaRef,
            "mediaType": clip.mediaType.rawValue,
            "sourceClipType": clip.sourceClipType.rawValue,
            "label": label(clip),
            "trackIndex": location.trackIndex,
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

/// The @tokens mentions put in a draft: one word each, made unique against the mentions already there.
extension AgentMention {
    static let clipLabelMaxLength = 24

    public static func mediaDisplayName(assetName: String, assetId: String, existing: [AgentMention]) -> String {
        let base = makeDisplayName(from: assetName)
        if !existing.contains(where: { $0.displayName == base && $0.mediaRef != assetId }) {
            return base
        }
        return "\(base)#\(assetId.prefix(6))"
    }

    public static func clipDisplayName(clip: Clip, label: String, trackLabel: String, fps: Int, existing: [AgentMention]) -> String {
        var shortLabel = makeDisplayName(from: label)
        if shortLabel.count > clipLabelMaxLength {
            shortLabel = String(shortLabel.prefix(clipLabelMaxLength)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        }
        let base = makeDisplayName(from: "\(shortLabel)-\(trackLabel)-\(formatTimecode(frame: clip.startFrame, fps: fps))")
        let candidate = base.isEmpty ? "Clip-\(clip.id.prefix(6))" : base
        if !existing.contains(where: { $0.displayName == candidate && $0.clipId != clip.id }) {
            return candidate
        }
        return "\(candidate)#\(clip.id.prefix(6))"
    }

    public static func rangeDisplayName(_ range: AgentTimelineRangeMention, existing: [AgentMention]) -> String {
        let base = makeDisplayName(from: "Range-\(range.startTimecode)-\(range.endTimecode)")
        let candidate = base.isEmpty ? "Range-\(range.startFrame)-\(range.endFrame)" : base
        if !existing.contains(where: { $0.displayName == candidate && $0.timelineRange != range }) {
            return candidate
        }
        return "\(candidate)#\(range.startFrame)-\(range.endFrame)"
    }
}
