import Foundation

/// manage_tracks: reorder, name, configure and remove tracks.
public enum TrackTools {
    private struct TrackUpdate {
        let id: String
        let muted: Bool?
        let hidden: Bool?
        let syncLocked: Bool?
        let name: String?
        let includesName: Bool
    }

    public static func manageTracks(_ project: AgentProjectState, _ args: [String: Any]) throws -> AgentEdit {
        try validateUnknownKeys(args, allowed: ["reorder", "set", "remove"], path: "manage_tracks")
        let tracks = project.timeline.tracks

        func trackId(_ index: Int, _ path: String) throws -> String {
            guard tracks.indices.contains(index) else {
                throw ToolError("\(path): track index \(index) out of range (timeline has \(tracks.count) tracks)")
            }
            return tracks[index].id
        }

        func trackId(_ entry: [String: Any], _ path: String) throws -> String {
            if let id = entry["trackId"] as? String {
                guard entry["index"] == nil, tracks.contains(where: { $0.id == id }) else {
                    throw ToolError("\(path): pass one current trackId or index")
                }
                return id
            }
            guard entry["trackId"] == nil, let index = exactJSONInt(entry["index"]) else {
                throw ToolError("\(path): pass one current trackId or index")
            }
            return try trackId(index, path)
        }

        var reorders: [(id: String, to: Int)] = []
        for (i, raw) in (args["reorder"] as? [Any] ?? []).enumerated() {
            guard let entry = raw as? [String: Any] else { throw ToolError("reorder[\(i)] must be an object") }
            let path = "reorder[\(i)]"
            try validateUnknownKeys(entry, allowed: ["trackId", "index", "to"], path: path)
            guard let to = exactJSONInt(entry["to"]) else {
                throw ToolError("\(path): 'to' is required and must be an integer")
            }
            let id = try trackId(entry, path)
            guard let from = tracks.firstIndex(where: { $0.id == id }),
                  tracks.indices.contains(to), tracks[from].type == tracks[to].type else {
                throw ToolError("\(path): destination index \(to) is outside the track's type zone")
            }
            reorders.append((id, to))
        }

        var updates: [TrackUpdate] = []
        for (i, raw) in (args["set"] as? [Any] ?? []).enumerated() {
            guard let entry = raw as? [String: Any] else { throw ToolError("set[\(i)] must be an object") }
            let path = "set[\(i)]"
            try validateUnknownKeys(entry, allowed: ["trackId", "index", "muted", "hidden", "syncLocked", "name"], path: path)
            let muted = entry["muted"] as? Bool
            let hidden = entry["hidden"] as? Bool
            let syncLocked = entry["syncLocked"] as? Bool
            let includesName = entry.keys.contains("name")
            var name: String?
            if includesName {
                guard let rawName = entry["name"] as? String else {
                    throw ToolError("\(path).name must be a string")
                }
                do {
                    name = try TrackName.normalized(rawName)
                } catch {
                    throw ToolError("\(path).name must be one line of at most \(TrackName.maximumLength) characters")
                }
            }
            guard muted != nil || hidden != nil || syncLocked != nil || includesName else {
                throw ToolError("\(path): pass at least one of muted, hidden, syncLocked, name")
            }
            updates.append(TrackUpdate(id: try trackId(entry, path), muted: muted, hidden: hidden,
                                       syncLocked: syncLocked, name: name, includesName: includesName))
        }

        var removeIds: [String] = []
        for (i, raw) in (args["remove"] as? [Any] ?? []).enumerated() {
            let path = "remove[\(i)]"
            if let entry = raw as? [String: Any] {
                try validateUnknownKeys(entry, allowed: ["trackId", "index"], path: path)
                removeIds.append(try trackId(entry, path))
                continue
            }
            guard let index = exactJSONInt(raw) else {
                throw ToolError("\(path) must be an integer index or track selector object")
            }
            removeIds.append(try trackId(index, path))
        }

        guard !reorders.isEmpty || !updates.isEmpty || !removeIds.isEmpty else {
            throw ToolError("Nothing to do — pass at least one of reorder, set, remove.")
        }

        let multicamTrackIds = Set(tracks.filter { $0.clips.contains { $0.multicamGroupId != nil } }.map(\.id))
        if removeIds.contains(where: { multicamTrackIds.contains($0) }) {
            throw ToolError("A multicam group's track can't be removed — delete the group's clips first (remove_clips) and the empty track prunes itself.")
        }
        if updates.contains(where: { multicamTrackIds.contains($0.id) && $0.syncLocked == false }) {
            throw ToolError("Sync lock stays on for a multicam group's tracks — unlocking would let ripples shift the group's members apart.")
        }

        let removeIdSet = Set(removeIds)
        let removedTracks = tracks.indices.compactMap { i -> [String: Any]? in
            guard removeIdSet.contains(tracks[i].id) else { return nil }
            return ["trackId": tracks[i].id, "index": i, "label": project.timeline.trackDesignation(at: i), "type": tracks[i].type.rawValue]
        }

        var next = project.timeline
        var reorderResults: [[String: Any]] = []
        for r in reorders {
            guard let from = next.tracks.firstIndex(where: { $0.id == r.id }) else { continue }
            next.reorderTrack(id: r.id, toward: r.to)
            let to = next.tracks.firstIndex { $0.id == r.id } ?? from
            reorderResults.append(["trackId": r.id, "from": from, "to": to, "changed": from != to])
        }
        var renamedTracks: [[String: Any]] = []
        for update in updates {
            guard let idx = next.tracks.firstIndex(where: { $0.id == update.id }) else { continue }
            if let muted = update.muted { next.tracks[idx].muted = muted }
            if let hidden = update.hidden { next.tracks[idx].hidden = hidden }
            if let syncLocked = update.syncLocked { next.tracks[idx].syncLocked = syncLocked }
            if update.includesName {
                let changed = next.tracks[idx].name != update.name
                next.tracks[idx].name = update.name
                renamedTracks.append(["trackId": update.id, "name": update.name ?? NSNull(), "changed": changed])
            }
        }
        if !removeIdSet.isEmpty { next.removeTracks(ids: removeIdSet) }

        let order = next.tracks.indices.map { i -> [String: Any] in
            let track = next.tracks[i]
            var entry: [String: Any] = [
                "trackId": track.id,
                "index": i,
                "label": next.trackDesignation(at: i),
                "type": track.type.rawValue,
            ]
            if let name = track.name { entry["name"] = name }
            if track.muted { entry["muted"] = true }
            if track.hidden { entry["hidden"] = true }
            if !track.syncLocked { entry["syncLocked"] = false }
            return entry
        }
        var extra: [String: Any] = ["tracks": order]
        if !reorderResults.isEmpty { extra["reordered"] = reorderResults }
        if !renamedTracks.isEmpty { extra["renamed"] = renamedTracks }
        if !removedTracks.isEmpty { extra["removedTracks"] = removedTracks }
        return AgentEdit(actionName: "Manage Tracks (Agent)", timeline: next, extra: extra)
    }
}
