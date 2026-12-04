import Foundation
import Testing
@testable import Videro

@Suite("Edit history log")
struct EditHistoryLogTests {
    private func state(clipStart: Int) -> HistoryState {
        let clip = Fixtures.clip(id: "c1", start: clipStart, duration: 30)
        var timeline = Fixtures.timeline(tracks: [Fixtures.videoTrack(id: "v1", clips: [clip])])
        timeline.id = "t1"
        return HistoryState(timelines: [timeline], multicamGroups: [], storyboard: nil, media: MediaManifest())
    }

    private func write(_ events: [EditHistory.Event], to directory: URL) async {
        let (stream, continuation) = AsyncStream.makeStream(of: EditHistory.Event.self)
        events.forEach { continuation.yield($0) }
        continuation.finish()
        await EditHistoryLog(directory: directory).consume(stream)
    }

    private func entries(in directory: URL) throws -> [HistoryEntry] {
        try String(contentsOf: directory.appending(path: "history.jsonl"), encoding: .utf8)
            .split(separator: "\n")
            .map { try HistoryEntry.decoder().decode(HistoryEntry.self, from: Data($0.utf8)) }
    }

    private func event(_ kind: HistoryEntry.Kind, _ state: HistoryState?) -> EditHistory.Event {
        EditHistory.Event(entry: HistoryEntry(seq: 0, date: .now, kind: kind), state: state)
    }

    @Test func logRebuildsEveryStateFromItsSnapshotAndChanges() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "history-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let opened = state(clipStart: 0), moved = state(clipStart: 60)

        await write([event(.snapshot, opened), event(.edit, moved), event(.request, nil), event(.undo, opened)], to: directory)

        let log = try entries(in: directory)
        #expect(log.map(\.kind) == [.snapshot, .edit, .request, .undo])
        #expect(log.map(\.seq) == [1, 2, 3, 4])
        let snapshot = try Data(contentsOf: directory.appending(path: try #require(log[0].snapshot)))
        let base = try JSONValue(jsonData: (snapshot as NSData).decompressed(using: .lzfse) as Data)
        let afterEdit = try HistoryChange.apply(try #require(log[1].changes), to: base)
        #expect(afterEdit == (try JSONValue(jsonData: moved.encoded())))
        #expect(try HistoryChange.apply(try #require(log[3].changes), to: afterEdit) == base)
    }

    @Test func reopeningAtTheLoggedStateContinuesWithoutASnapshot() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "history-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }

        await write([event(.snapshot, state(clipStart: 0)), event(.edit, state(clipStart: 60))], to: directory)
        await write([event(.snapshot, state(clipStart: 60)), event(.edit, state(clipStart: 90))], to: directory)
        await write([event(.snapshot, state(clipStart: 10))], to: directory)

        #expect(try entries(in: directory).map(\.kind) == [.snapshot, .edit, .edit, .snapshot])
        #expect(try entries(in: directory).map(\.seq) == [1, 2, 3, 4])
    }
}
