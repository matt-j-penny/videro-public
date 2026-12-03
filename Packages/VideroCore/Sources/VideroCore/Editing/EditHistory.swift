/// Undo and redo as project snapshots: each action keeps the timelines and media library before and after it.
public struct EditHistory: Sendable {
    /// What an action can change: every timeline and the media library.
    public struct Snapshot: Sendable, Equatable {
        public var timelines: [Timeline]
        public var manifest: MediaManifest

        public init(timelines: [Timeline], manifest: MediaManifest) {
            self.timelines = timelines
            self.manifest = manifest
        }
    }

    public struct Entry: Sendable, Equatable {
        public let actionName: String
        /// The timeline the action was made on.
        public let timelineId: String
        public let before: Snapshot
        public let after: Snapshot
    }

    public static let defaultLimit = 100

    public private(set) var undoStack: [Entry] = []
    public private(set) var redoStack: [Entry] = []
    private let limit: Int

    public init(limit: Int = EditHistory.defaultLimit) {
        self.limit = max(1, limit)
    }

    public var undoActionName: String? { undoStack.last?.actionName }
    public var redoActionName: String? { redoStack.last?.actionName }

    /// Records an edit; returns false and records nothing when neither the timelines nor the media library changed.
    @discardableResult
    public mutating func record(_ actionName: String, timelineId: String, before: Snapshot, after: Snapshot) -> Bool {
        guard before != after else { return false }
        undoStack.append(Entry(actionName: actionName, timelineId: timelineId, before: before, after: after))
        if undoStack.count > limit { undoStack.removeFirst(undoStack.count - limit) }
        redoStack.removeAll()
        return true
    }

    /// The entry to undo: restore its `before` snapshot.
    public mutating func undo() -> Entry? {
        guard let entry = undoStack.popLast() else { return nil }
        redoStack.append(entry)
        return entry
    }

    /// The entry to redo: restore its `after` snapshot.
    public mutating func redo() -> Entry? {
        guard let entry = redoStack.popLast() else { return nil }
        undoStack.append(entry)
        return entry
    }

    public mutating func removeAll() {
        undoStack.removeAll()
        redoStack.removeAll()
    }
}
