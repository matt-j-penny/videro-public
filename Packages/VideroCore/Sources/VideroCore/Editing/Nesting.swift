import Foundation

extension Timeline {
    /// How deep nested timelines render and export; deeper nests are dropped.
    public static let maxNestDepth = 8

    /// Whether nesting `childId` into `hostId` would make a timeline contain itself.
    public static func nestingCreatesCycle(child childId: String, host hostId: String, resolve: (String) -> Timeline?) -> Bool {
        if childId == hostId { return true }
        guard let child = resolve(childId) else { return false }
        return child.reachableTimelines(resolve: resolve).contains { $0.id == hostId }
    }

    /// Why `child` can't nest into this timeline, or nil if it can.
    public func nestRefusal(for child: Timeline, resolve: (String) -> Timeline?) -> String? {
        if child.totalFrames == 0 {
            return "\"\(child.name)\" is empty. Add clips before nesting it."
        }
        if Self.nestingCreatesCycle(child: child.id, host: id, resolve: resolve) {
            return "Can't nest \"\(child.name)\" — it would contain itself."
        }
        return nil
    }
}
