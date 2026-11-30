import Foundation
import VideroCore

/// The project's timelines as tabs: which one is in front and which are open, saved the way the Mac saves them.
extension Engine {
    /// Brings timeline `id` to the front and opens its tab. Not an undo step, as on the Mac.
    mutating func activateTimeline(_ id: String) {
        guard file != nil, file!.timelines.contains(where: { $0.id == id }) else { return }
        file!.activeTimelineId = id
        if !(file!.openTimelineIds ?? []).contains(id) {
            file!.openTimelineIds = (file!.openTimelineIds ?? []) + [id]
        }
    }
}
