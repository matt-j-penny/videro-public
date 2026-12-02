import Foundation
import Testing
@testable import EngineKit
import VideroCore

@Suite("Engine agent mentions")
struct MentionTests {
    private func project() throws -> (URL, Engine, Timeline) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mentions-\(UUID().uuidString).videro", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let clip = Clip(mediaRef: "m1", mediaType: .video, sourceClipType: .video, startFrame: 30, durationFrames: 60)
        let timeline = Timeline(name: "Main", fps: 30, tracks: [Track(type: .video, clips: [clip])])
        try JSONEncoder().encode(ProjectFile(timelines: [timeline], activeTimelineId: timeline.id))
            .write(to: url.appendingPathComponent(ProjectPackage.timelineFilename))
        var engine = Engine()
        _ = engine.handle(line: #"{"id":1,"command":"open","path":"\#(url.path)"}"#)
        return (url, engine, timeline)
    }

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }

    @Test func clipAndRangeMentionsAreNamedAndDescribedByTheSharedRules() throws {
        var (url, engine, timeline) = try project()
        defer { try? FileManager.default.removeItem(at: url) }
        let clipId = timeline.tracks[0].clips[0].id
        let clips = try #require(engine.handle(line: #"{"id":2,"command":"clipMentions","timelineId":"\#(timeline.id)","clipIds":["\#(clipId)"]}"#).mentions)
        #expect(clips.map(\.displayName) == ["m1-V1-00:00:01:00"])
        let ranges = try #require(engine.handle(line: #"{"id":3,"command":"rangeMention","timelineId":"\#(timeline.id)","frames":[0,30],"mentions":\#(try json(clips))}"#).mentions)
        #expect(ranges.first?.timelineRange?.endFrame == 30)

        let all = clips + ranges
        let hint = engine.handle(line: #"{"id":4,"command":"mentionHint","timelineId":"\#(timeline.id)","texts":["Trim @\#(clips[0].displayName)"],"mentions":\#(try json(all))}"#)
        #expect(hint.mentions?.map(\.id) == [clips[0].id])
        let expected = MentionContext.hint([clips[0]], timeline: timeline) { _ in "m1" }
        #expect(hint.hint == expected)
    }
}
