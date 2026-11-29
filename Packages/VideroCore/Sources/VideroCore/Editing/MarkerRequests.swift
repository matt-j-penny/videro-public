import Foundation

/// One pass of the Agent over the open marker comments.
public struct MarkerRequestRun: Equatable, Sendable {
    public let markerIDs: Set<String>

    public init(markerIDs: Set<String>) {
        self.markerIDs = markerIDs
    }

    /// Markers whose comment asks for something and is still waiting for work.
    public static func requests(in markers: [TimelineMarker]) -> [TimelineMarker] {
        markers
            .filter { $0.status == .open && !$0.comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.startFrame < $1.startFrame }
    }

    /// Share of this run's markers that are no longer open; a deleted marker counts as done.
    public func progress(in markers: [TimelineMarker]) -> Double {
        guard !markerIDs.isEmpty else { return 1 }
        let stillOpen = markers.count { markerIDs.contains($0.id) && $0.status == .open }
        return Double(markerIDs.count - stillOpen) / Double(markerIDs.count)
    }

    public static func prompt(for requests: [TimelineMarker]) -> String {
        let list = requests.map { marker in
            let span = marker.isRange ? "frames \(marker.startFrame)–\(marker.endFrame)" : "frame \(marker.startFrame)"
            return "- markerId \(marker.id) (\(marker.name), \(span)): \(marker.comment)"
        }.joined(separator: "\n")
        return """
        Apply the changes requested in these timeline markers. Work through them one at a time, in order. \
        For each marker: make the edit its comment asks for at that point in the timeline, check the result, \
        then set that marker's status to review with manage_markers before starting the next one. \
        If a request is unclear or can't be done, leave that marker open and say why at the end.

        \(list)
        """
    }
}
