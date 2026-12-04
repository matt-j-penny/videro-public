import Foundation

/// Sends a project's edits, undo, redo and AI requests to its history log, which writes them off the main actor.
@MainActor
final class EditHistory {
    struct ToolCall: Sendable {
        let name: String
        let arguments: JSONValue
        let client: String?
    }

    /// The tool call running now, so the edits it makes name the tool and its arguments.
    @TaskLocal static var toolCall: ToolCall?

    struct Event: Sendable {
        var entry: HistoryEntry
        var state: HistoryState?
    }

    private var continuation: AsyncStream<Event>.Continuation?
    private var lastState: HistoryState?
    /// The project has loaded; the log starts as soon as it also has an id.
    private(set) var isRequested = false

    /// Starts the log for a project; it writes a snapshot when the log doesn't already end on this state.
    func start(projectId: String?, state: HistoryState) {
        isRequested = true
        guard continuation == nil, let projectId else { return }
        // ponytail: unbounded buffer; coalesce queued states if bursts of edits ever back it up.
        let (stream, continuation) = AsyncStream.makeStream(of: Event.self)
        self.continuation = continuation
        let log = EditHistoryLog(directory: EditHistoryLog.directory(projectId: projectId))
        Task { await log.consume(stream) }
        lastState = state
        continuation.yield(Event(entry: HistoryEntry(seq: 0, date: .now, kind: .snapshot), state: state))
    }

    /// Records the state after a change; nothing is written when the state is unchanged.
    func record(_ kind: HistoryEntry.Kind, action: String?, state: HistoryState, timelineId: String) {
        guard let continuation, state != lastState else { return }
        lastState = state
        var entry = HistoryEntry(seq: 0, date: .now, kind: kind)
        entry.timelineId = timelineId
        if kind != .change {
            entry.action = action
            attribute(&entry)
        }
        continuation.yield(Event(entry: entry, state: state))
    }

    func recordRequest(text: String, session: String) {
        guard let continuation else { return }
        var entry = HistoryEntry(seq: 0, date: .now, kind: .request)
        entry.author = .chat
        entry.session = session
        entry.text = text
        continuation.yield(Event(entry: entry))
    }

    /// Ends the log; entries already sent are still written.
    func finish() {
        isRequested = false
        continuation?.finish()
        continuation = nil
    }

    private func attribute(_ entry: inout HistoryEntry) {
        guard let origin = Analytics.origin else {
            entry.author = .manual
            return
        }
        entry.author = origin.source == "mcp" ? .mcp : .chat
        entry.session = origin.sessionID
        if let call = Self.toolCall {
            entry.tool = call.name
            entry.arguments = call.arguments
            entry.client = call.client
        }
    }
}
