import Foundation
import VideroCore

/// @mentions of media, clips and timeline ranges in the agent draft, named and described by VideroCore's rules.
extension Engine {
    func handleMentionCommand(_ request: EngineRequest) throws -> EngineResponse {
        guard let file else { throw EngineError(code: "no_project", message: "Open a project first") }
        let existing = request.mentions ?? []
        let timeline = request.timelineId.flatMap { id in file.timelines.first { $0.id == id } }
        var response = EngineResponse(id: request.id, ok: true)
        switch request.command {
        case "mediaMentions":
            guard let ids = request.mediaIds else { throw EngineError(code: "invalid_request", message: "mediaMentions requires mediaIds") }
            var mentions = existing
            for id in ids {
                guard let entry = manifest.entries.first(where: { $0.id == id }),
                      !mentions.contains(where: { $0.mediaRef == id && !$0.referencesTimelineContext }) else { continue }
                let name = AgentMention.mediaDisplayName(assetName: entry.name, assetId: id, existing: mentions)
                mentions.append(AgentMention(displayName: name, mediaRef: id, type: entry.type))
            }
            response.mentions = Array(mentions.dropFirst(existing.count))
        case "clipMentions":
            guard let timeline, let ids = request.clipIds else {
                throw EngineError(code: "invalid_request", message: "clipMentions requires timelineId and clipIds")
            }
            var mentions = existing
            let requested = Set(ids)
            for (trackIndex, track) in timeline.tracks.enumerated() {
                for clip in track.clips where requested.contains(clip.id) && !mentions.contains(where: { $0.clipId == clip.id }) {
                    let name = AgentMention.clipDisplayName(
                        clip: clip, label: clipLabel(clip), trackLabel: timeline.trackDesignation(at: trackIndex),
                        fps: timeline.fps, existing: mentions
                    )
                    mentions.append(AgentMention(displayName: name, mediaRef: clip.mediaRef, type: clip.mediaType, clipId: clip.id))
                }
            }
            response.mentions = Array(mentions.dropFirst(existing.count))
        case "rangeMention":
            guard let timeline, let frames = request.frames, frames.count == 2, frames[0] < frames[1], frames[0] >= 0 else {
                throw EngineError(code: "invalid_request", message: "rangeMention requires timelineId and frames [start, end) with start < end")
            }
            let range = AgentTimelineRangeMention(startFrame: frames[0], endFrame: frames[1], fps: timeline.fps)
            response.mentions = existing.contains { $0.timelineRange == range }
                ? []
                : [AgentMention(displayName: AgentMention.rangeDisplayName(range, existing: existing), timelineRange: range)]
        case "mentionHint":
            let referenced = MentionContext.referencedMentions(existing, in: request.texts?.first ?? "")
            response.mentions = referenced
            if !referenced.isEmpty {
                response.hint = MentionContext.hint(referenced, timeline: timeline, label: clipLabel)
            }
        default:
            throw EngineError(code: "invalid_request", message: "Unknown mention command \(request.command)")
        }
        return response
    }

    /// The name the timeline draws on a clip.
    func clipLabel(_ clip: Clip) -> String {
        if clip.mediaType == .text {
            let content = clip.textContent ?? ""
            return content.isEmpty ? "Text" : content.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        }
        if clip.sourceClipType == .sequence, let nested = file?.timelines.first(where: { $0.id == clip.mediaRef }) {
            return nested.name
        }
        return manifest.entries.first { $0.id == clip.mediaRef }?.name ?? clip.mediaRef
    }
}
