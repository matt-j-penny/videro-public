import Testing
@testable import Videro

@Suite struct TranscriptIndexTests {
    private func row(_ id: String, text: String, start: Int) -> TimelineTranscriptRow {
        TimelineTranscriptRow(id: id, clipId: "source", text: text, startFrame: start, endFrame: start + 10)
    }

    @Test func searchMatchesTranscriptTextCaseInsensitively() {
        let rows = [
            row("first", text: "Opening line", start: 0),
            row("second", text: "A HIDDEN feature", start: 10),
            row("third", text: "Another hidden detail", start: 20),
        ]

        let matches = TranscriptBrowserNavigation.rows(
            rows,
            matching: " hidden "
        )

        #expect(matches.map(\.id) == ["second", "third"])
    }
}
