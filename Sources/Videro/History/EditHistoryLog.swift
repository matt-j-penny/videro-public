import CryptoKit
import Foundation

/// A project's history log: `history.jsonl`, one entry per line, beside compressed snapshots.
/// Every entry after a snapshot holds only what changed, so any point can be rebuilt by replaying from it.
actor EditHistoryLog {
    nonisolated static func directory(projectId: String) -> URL {
        URL.applicationSupportDirectory.appending(path: "Videro/Edit History/\(projectId)", directoryHint: .isDirectory)
    }

    /// The last entry's number and state hash, so a reopened project continues the log.
    private struct Head: Codable {
        var seq = 0
        var state: String?
    }

    private let directory: URL
    private var head = Head()
    private var current: JSONValue?
    private var handle: FileHandle?

    init(directory: URL) {
        self.directory = directory
    }

    private var headURL: URL { directory.appending(path: "head.json") }

    func consume(_ events: AsyncStream<EditHistory.Event>) async {
        for await event in events {
            do {
                try append(event)
            } catch {
                Log.project.warning("edit history write failed kind=\(event.entry.kind.rawValue) seq=\(head.seq + 1): \(Log.detail(error))")
            }
        }
        try? handle?.close()
    }

    private func append(_ event: EditHistory.Event) throws {
        if handle == nil { try open() }
        var entry = event.entry
        var next = head
        var nextCurrent = current
        if let state = event.state {
            let data = try state.encoded()
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            let value = try JSONValue(jsonData: data)
            if entry.kind == .snapshot {
                guard hash != head.state else {
                    current = value
                    return
                }
                let name = "snapshots/\(head.seq + 1).json.lzfse"
                try (data as NSData).compressed(using: .lzfse).write(to: directory.appending(path: name), options: .atomic)
                entry.snapshot = name
            } else {
                guard hash != head.state else { return }
                guard let before = current else { throw CocoaError(.coderInvalidValue) }
                entry.changes = HistoryChange.diff(from: before, to: value)
            }
            entry.state = hash
            next.state = hash
            nextCurrent = value
        }
        next.seq += 1
        entry.seq = next.seq
        var line = try HistoryEntry.encoder().encode(entry)
        line.append(0x0A)
        try handle?.write(contentsOf: line)
        try JSONEncoder().encode(next).write(to: headURL, options: .atomic)
        head = next
        current = nextCurrent
    }

    private func open() throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory.appending(path: "snapshots"), withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: headURL) {
            do {
                head = try JSONDecoder().decode(Head.self, from: data)
            } catch {
                Log.project.warning("edit history head unreadable, starting from a snapshot: \(Log.detail(error))")
            }
        }
        let logURL = directory.appending(path: "history.jsonl")
        if !fileManager.fileExists(atPath: logURL.path) {
            guard fileManager.createFile(atPath: logURL.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        }
        let handle = try FileHandle(forWritingTo: logURL)
        try handle.seekToEnd()
        self.handle = handle
    }
}

extension JSONValue {
    init(jsonData data: Data) throws {
        self.init(jsonObject: try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed))
    }

    /// Converts a JSONSerialization or tool-argument value; anything that isn't JSON becomes null.
    init(jsonObject value: Any) {
        switch value {
        case let string as String:
            self = .string(string)
        case let number as NSNumber:
            self = CFGetTypeID(number) == CFBooleanGetTypeID() ? .bool(number.boolValue) : .number(number.doubleValue)
        case let array as [Any]:
            self = .array(array.map(JSONValue.init(jsonObject:)))
        case let object as [String: Any]:
            self = .object(object.mapValues(JSONValue.init(jsonObject:)))
        default:
            self = .null
        }
    }
}
