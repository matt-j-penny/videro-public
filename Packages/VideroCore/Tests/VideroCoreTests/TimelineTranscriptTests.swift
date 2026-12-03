import Foundation
import Testing
@testable import VideroCore

@Suite("TimelineTranscript")
struct TimelineTranscriptTests {
    private func row(_ id: String, start: Int, duration: Int = 10) -> TimelineTranscriptRow {
        TimelineTranscriptRow(id: id, clipId: "source", text: id, startFrame: start, endFrame: start + duration)
    }

    private func cue(_ id: String, _ text: String, start: Int, group: String) -> Clip {
        var clip = Clip(id: id, mediaRef: "text", mediaType: .text, startFrame: start, durationFrames: 20)
        clip.textContent = text
        clip.captionGroupId = group
        return clip
    }

    @Test func formatsDurationToOneDecimalSecond() {
        #expect(row("a", start: 0, duration: 30).durationLabel(fps: 30) == "1.0s")
        #expect(row("a", start: 0, duration: 45).durationLabel(fps: 30) == "1.5s")
        #expect(row("a", start: 0, duration: 10).durationLabel(fps: 30) == "0.3s")
    }

    @Test(arguments: [(duration: 0, fps: 30), (duration: 30, fps: 0)])
    func rejectsInvalidDuration(duration: Int, fps: Int) {
        #expect(row("a", start: 0, duration: duration).durationLabel(fps: fps) == nil)
    }

    @Test func captionGroupsListEachGroupsCuesInTimelineOrder() throws {
        let timeline = Timeline(name: "Main", fps: 30, tracks: [
            Track(type: .video, clips: [cue("second", "Second cue", start: 30, group: "imported-vtt"),
                                        cue("first", "First cue", start: 0, group: "imported-vtt")]),
            Track(type: .video, clips: [cue("translated", "Premier sous-titre", start: 0, group: "translated-vtt")]),
        ])

        let groups = TimelineTranscriptDocument.captionGroups(in: timeline)
        let first = try #require(groups.first)

        #expect(groups.map(\.sourceCaptionGroupId) == ["imported-vtt", "translated-vtt"])
        #expect(first.sourceTrackId == timeline.tracks[0].id)
        #expect(first.rows.map(\.text) == ["First cue", "Second cue"])
    }

    @Test func dominantSpeechKeepsTheTrackThatSpeaksMost() throws {
        func words(_ count: Int) -> TranscriptionResult {
            let words = (0..<count).map { TranscriptionWord(text: "word\($0)", start: Double($0) * 0.2, end: Double($0) * 0.2 + 0.1) }
            return TranscriptionResult(text: words.map(\.text).joined(separator: " "), language: nil, words: words, segments: [])
        }
        let quiet = Clip(id: "quiet", mediaRef: "a", mediaType: .audio, startFrame: 0, durationFrames: 90)
        let talky = Clip(id: "talky", mediaRef: "b", mediaType: .audio, startFrame: 0, durationFrames: 90)
        let timeline = Timeline(name: "Main", fps: 30, tracks: [Track(type: .audio, clips: [quiet]), Track(type: .audio, clips: [talky])])

        let document = try #require(TimelineTranscriptDocument.dominantSpeech(
            in: timeline, targets: [quiet, talky], results: ["a": words(2), "b": words(10)]
        ))

        #expect(!document.rows.isEmpty && document.rows.allSatisfy { $0.clipId == "talky" })
        #expect(TimelineTranscriptDocument.dominantSpeech(in: timeline, targets: [quiet, talky], results: [:]) == nil)
    }

    @Test func currentRowUsesHalfOpenTimelineRanges() {
        let index = TimelineTranscriptPlayheadIndex(sortedRows: [row("first", start: 0), row("second", start: 10)])

        #expect(index.currentRow(at: -1) == nil)
        #expect(index.currentRow(at: 0)?.id == "first")
        #expect(index.currentRow(at: 9)?.id == "first")
        #expect(index.currentRow(at: 10)?.id == "second")
        #expect(index.currentRow(at: 19)?.id == "second")
        #expect(index.currentRow(at: 20) == nil)
    }

    @Test func currentRowFallsBackToEarlierOverlappingRow() {
        let index = TimelineTranscriptPlayheadIndex(sortedRows: [row("long", start: 0, duration: 100), row("short", start: 10, duration: 5)])

        #expect(index.currentRow(at: 14)?.id == "short")
        #expect(index.currentRow(at: 15)?.id == "long")
        #expect(index.currentRow(at: 99)?.id == "long")
        #expect(index.currentRow(at: 100) == nil)
    }
}
