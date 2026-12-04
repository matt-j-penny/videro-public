import Foundation
import Testing
@testable import VideroCore

@Suite("HistoryChange")
struct HistoryChangeTests {
    private func json(_ text: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    @Test(arguments: [
        (#"{"a": 1, "b": "x"}"#, #"{"a": 2, "c": true}"#),
        (#"{"clips": [{"id": "a", "start": 0}, {"id": "b", "start": 10}]}"#,
         #"{"clips": [{"id": "b", "start": 5}, {"id": "c", "start": 20}]}"#),
        (#"{"tracks": [{"id": "t", "clips": [{"id": "a", "x": 1}]}]}"#,
         #"{"tracks": [{"id": "t", "clips": [{"id": "a", "x": 2}, {"id": "b", "x": 3}]}]}"#),
        (#"{"words": ["um", "so"]}"#, #"{"words": ["so"]}"#),
        (#"{"storyboard": null}"#, #"{"storyboard": {"parts": []}}"#),
    ])
    func replayingTheDiffRebuildsTheNewState(old: String, new: String) throws {
        let before = try json(old), after = try json(new)
        #expect(try HistoryChange.apply(HistoryChange.diff(from: before, to: after), to: before) == after)
    }

    @Test func aMovedClipIsOneChangeAddressedByItsId() throws {
        let before = try json(#"{"clips": [{"id": "a", "start": 0, "name": "Intro"}, {"id": "b", "start": 10}]}"#)
        let after = try json(#"{"clips": [{"id": "a", "start": 30, "name": "Intro"}, {"id": "b", "start": 10}]}"#)

        #expect(HistoryChange.diff(from: before, to: after) == [
            HistoryChange(op: .set, path: [.key("clips"), .id("a"), .key("start")], value: .number(30)),
        ])
        #expect(HistoryChange.diff(from: before, to: before).isEmpty)
    }

    @Test func aRebuiltStateDecodesBackIntoTheModel() throws {
        let state = HistoryState(timelines: [Timeline()], multicamGroups: [], storyboard: nil, media: MediaManifest())
        let value = try JSONDecoder().decode(JSONValue.self, from: state.encoded())
        let rebuilt = try JSONDecoder().decode(HistoryState.self, from: JSONEncoder().encode(value))
        #expect(rebuilt == state)
    }

    @Test func entriesRoundTripThroughALogLine() throws {
        var entry = HistoryEntry(seq: 3, date: Date(timeIntervalSince1970: 1_800_000_000), kind: .edit)
        entry.author = .mcp
        entry.changes = [HistoryChange(op: .reorder, path: [.key("clips")], ids: ["b"], added: ["b": .object(["id": .string("b")])])]
        let line = try HistoryEntry.encoder().encode(entry)
        #expect(try HistoryEntry.decoder().decode(HistoryEntry.self, from: line) == entry)
    }
}
