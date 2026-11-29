import Foundation

extension Timeline {
    /// Where the track at `index` lands when moved toward `target`: visual tracks stay above audio, audio below.
    public func zoneClampedIndex(forTrackAt index: Int, toward target: Int) -> Int {
        let firstAudioIndex = tracks.firstIndex { $0.type == .audio } ?? tracks.count
        let isAudio = tracks[index].type == .audio
        let lower = isAudio ? firstAudioIndex : 0
        let upper = isAudio ? tracks.count - 1 : firstAudioIndex - 1
        return Swift.max(lower, Swift.min(upper, target))
    }

    /// Moves track `id` toward `target` within its zone.
    public mutating func reorderTrack(id: String, toward target: Int) {
        guard let from = tracks.firstIndex(where: { $0.id == id }) else { return }
        let destination = zoneClampedIndex(forTrackAt: from, toward: target)
        guard destination != from else { return }
        tracks.insert(tracks.remove(at: from), at: destination)
    }

    public mutating func removeTracks(ids: Set<String>) {
        tracks.removeAll { ids.contains($0.id) }
    }
}
