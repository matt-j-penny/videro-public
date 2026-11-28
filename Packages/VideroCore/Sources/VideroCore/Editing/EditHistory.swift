/// Undo and redo as whole-timeline snapshots, the same unit the Mac editor's timeline-swap undo uses.
public struct EditHistory: Sendable {
    public struct Entry: Sendable, Equatable {
        public let actionName: String
        public let before: Timeline
        public let after: Timeline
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

    /// Records an edit; returns false and records nothing when the timeline did not change.
    @discardableResult
    public mutating func record(_ actionName: String, before: Timeline, after: Timeline) -> Bool {
        guard before != after else { return false }
        undoStack.append(Entry(actionName: actionName, before: before, after: after))
        if undoStack.count > limit { undoStack.removeFirst(undoStack.count - limit) }
        redoStack.removeAll()
        return true
    }

    /// The entry to undo: restore its `before` timeline.
    public mutating func undo() -> Entry? {
        guard let entry = undoStack.popLast() else { return nil }
        redoStack.append(entry)
        return entry
    }

    /// The entry to redo: restore its `after` timeline.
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
