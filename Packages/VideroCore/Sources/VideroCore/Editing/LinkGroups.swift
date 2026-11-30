import Foundation

extension Timeline {
    /// Clips a Link joins: `ids` expanded to their groups, when they span two media types and aren't already one group.
    public func linkTargets(for ids: Set<String>) -> Set<String>? {
        let ids = expandingToLinkGroups(ids)
        guard ids.count >= 2 else { return nil }
        let clips = ids.compactMap(clip(id:))
        guard clips.count == ids.count, Set(clips.map(\.mediaType)).count >= 2 else { return nil }
        let linkedGroups = clips.compactMap(\.linkGroupId)
        let ungrouped = clips.count - linkedGroups.count
        guard Set(linkedGroups).count != 1 || ungrouped != 0 else { return nil }
        return ids
    }

    /// Every linked clip in the groups of `ids`.
    public func unlinkTargets(for ids: Set<String>) -> Set<String> {
        expandingToLinkGroups(ids).filter { clip(id: $0)?.linkGroupId != nil }
    }

    /// Links `ids` into one new group, merging any groups they belong to. Returns the linked ids, or nil if they can't link.
    @discardableResult
    public mutating func linkClips(ids: Set<String>) -> Set<String>? {
        guard let targets = linkTargets(for: ids) else { return nil }
        let group = UUID().uuidString
        setLinkGroup(group, on: targets)
        return targets
    }

    /// Clears the link groups of `ids`. Returns the unlinked ids.
    @discardableResult
    public mutating func unlinkClips(ids: Set<String>) -> Set<String> {
        let targets = unlinkTargets(for: ids)
        setLinkGroup(nil, on: targets)
        return targets
    }

    private mutating func setLinkGroup(_ group: String?, on ids: Set<String>) {
        for t in tracks.indices {
            for c in tracks[t].clips.indices where ids.contains(tracks[t].clips[c].id) {
                tracks[t].clips[c].linkGroupId = group
            }
        }
    }
}
