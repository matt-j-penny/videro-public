import Foundation
import Testing
@testable import EngineKit
import VideroCore

@Suite("Engine markers")
struct EngineMarkerTests {
    private struct Project {
        let url: URL
        let timelineId: String
        var engine = Engine()

        init() throws {
            url = FileManager.default.temporaryDirectory.appendingPathComponent("markers-\(UUID().uuidString).videro", isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            var timeline = Timeline(tracks: [Track(type: .video, clips: [Clip(id: "c", mediaRef: "m", startFrame: 0, durationFrames: 100)])])
            timeline.markers = [
                TimelineMarker(id: "late", name: "Late", startFrame: 300, comment: "Trim the pause"),
                TimelineMarker(id: "early", name: "Early", startFrame: 20, durationFrames: 10, comment: "  "),
            ]
            timelineId = timeline.id
            try JSONEncoder().encode(ProjectFile(timelines: [timeline], activeTimelineId: timeline.id))
                .write(to: url.appendingPathComponent(ProjectPackage.timelineFilename))
            _ = engine.handle(line: #"{"id":1,"command":"open","path":"\#(url.path)"}"#)
        }

        mutating func send(_ fields: String) -> EngineResponse {
            engine.handle(line: #"{"id":2,"timelineId":"\#(timelineId)",\#(fields)}"#)
        }

        func markers(_ response: EngineResponse) -> [TimelineMarker] {
            response.project?.timelines[0].markers ?? response.previewTimeline?.markers ?? []
        }

        func remove() { try? FileManager.default.removeItem(at: url) }
    }

    @Test func theSummaryListsMarkersInDisplayOrder() throws {
        var p = try Project()
        defer { p.remove() }
        let response = p.engine.handle(line: #"{"id":1,"command":"open","path":"\#(p.url.path)"}"#)
        #expect(response.project?.timelines[0].markers.map(\.id) == ["early", "late"])
    }

    @Test func addingNamesTheMarkerByNumberAndUndoesInOneStep() throws {
        var p = try Project()
        defer { p.remove() }
        let added = p.send(#""command":"addMarker","frame":42"#)
        let id = try #require(added.markerId)
        let marker = try #require(p.markers(added).first { $0.id == id })
        #expect(marker.name == "Marker 1" && marker.startFrame == 42 && marker.durationFrames == 0 && marker.status == .open)
        #expect(added.editState?.undoActionName == "Add Marker")
        let undone = p.engine.handle(line: #"{"id":3,"command":"undo"}"#)
        #expect(p.markers(undone).map(\.id) == ["early", "late"])
    }

    @Test func updatingAppliesEveryFieldAsOneEdit() throws {
        var p = try Project()
        defer { p.remove() }
        let fields = #"{"id":"late","name":"  ","startFrame":250,"durationFrames":12,"color":{"r":1,"g":0,"b":0,"a":1},"comment":"Done","status":"resolved"}"#
        let response = p.send(#""command":"updateMarker","marker":\#(fields)"#)
        let marker = try #require(p.markers(response).first { $0.id == "late" })
        #expect(marker == TimelineMarker(id: "late", name: "Marker 1", startFrame: 250, durationFrames: 12,
                                         color: .init(r: 1, g: 0, b: 0, a: 1), comment: "Done", status: .resolved))
        #expect(response.editState?.undoActionName == "Edit Marker")
    }

    @Test(arguments: [
        #"{"id":"late","name":"A","startFrame":-1,"durationFrames":0,"color":{"r":1,"g":0,"b":0,"a":1},"comment":""}"#,
        #"{"id":"missing","name":"A","startFrame":1,"durationFrames":0,"color":{"r":1,"g":0,"b":0,"a":1},"comment":""}"#,
        #"{"id":"late","name":"A\nB","startFrame":1,"durationFrames":0,"color":{"r":1,"g":0,"b":0,"a":1},"comment":""}"#,
    ])
    func invalidUpdatesAreRefusedWithoutAnUndoStep(marker: String) throws {
        var p = try Project()
        defer { p.remove() }
        let response = p.send(#""command":"updateMarker","marker":\#(marker)"#)
        #expect(!response.ok && response.error == "invalid_marker")
        #expect(p.engine.handle(line: #"{"id":3,"command":"undo"}"#).changed == false)
    }

    @Test func dragsSnapEitherEndOfARangeToClipEdgesButNotToItself() throws {
        var p = try Project()
        defer { p.remove() }
        // The range's end lands 3 frames short of the clip end at 100; 1 px per frame is within the threshold.
        let preview = p.send(#""command":"moveMarker","markerId":"early","frame":87,"preview":true,"snap":{"pixelsPerFrame":1,"playheadFrame":500}"#)
        #expect(p.markers(preview).first { $0.id == "early" }?.startFrame == 90)
        #expect(preview.snap?.frame == 100 && preview.editState?.undoActionName == nil)
        let ownStart = p.send(#""command":"moveMarker","markerId":"early","frame":23,"preview":true,"snap":{"pixelsPerFrame":1,"playheadFrame":500}"#)
        #expect(p.markers(ownStart).first { $0.id == "early" }?.startFrame == 23)
    }

    @Test func committedDragsAreOneUndoStepNamedForWhatMoved() throws {
        var p = try Project()
        defer { p.remove() }
        let moved = p.send(#""command":"moveMarker","markerId":"late","frame":-40"#)
        #expect(p.markers(moved).first { $0.id == "late" }?.startFrame == 0)
        #expect(moved.editState?.undoActionName == "Move Marker")
        let resized = p.send(#""command":"moveMarker","markerId":"early","frame":60,"movingEnd":true"#)
        #expect(p.markers(resized).first { $0.id == "early" }?.durationFrames == 40)
        #expect(resized.editState?.undoActionName == "Change Marker Duration")
    }

    @Test func deletingRemovesTheMarkersAsOneStep() throws {
        var p = try Project()
        defer { p.remove() }
        let response = p.send(#""command":"deleteMarkers","markerIds":["early","late"]"#)
        #expect(p.markers(response).isEmpty && response.editState?.undoActionName == "Delete Markers")
        let missing = p.send(#""command":"deleteMarkers","markerIds":["early"]"#)
        #expect(missing.error == "invalid_marker")
    }

    @Test func markerRequestsAskForOpenCommentsAndReportProgressAsTheyMoveToReview() throws {
        var p = try Project()
        defer { p.remove() }
        let requests = try #require(p.send(#""command":"markerRequests""#).markerRequests)
        #expect(requests.markerIds == ["late"] && requests.prompt.contains("markerId late"))
        #expect(p.send(#""command":"markerRequestProgress","markerIds":["late"]"#).progress == 0)
        let review = #"{"id":"late","name":"Late","startFrame":300,"durationFrames":0,"color":{"r":0,"g":0.478,"b":1,"a":1},"comment":"Trim the pause","status":"review"}"#
        _ = p.send(#""command":"updateMarker","marker":\#(review)"#)
        #expect(p.send(#""command":"markerRequestProgress","markerIds":["late"]"#).progress == 1)
        #expect(p.send(#""command":"markerRequests""#).error == "no_marker_requests")
    }

    @Test func voiceNotesAddToTheDraftWithoutEditingTheTimeline() throws {
        var engine = Engine()
        let draft = #"{"id":"m","name":"M","startFrame":0,"durationFrames":0,"color":{"r":0,"g":0,"b":1,"a":1},"comment":"Check audio"}"#
        let response = engine.handle(line: ##"{"id":1,"command":"applyVoiceNote","marker":\##(draft),"voiceNote":" Tighten  this ","colorHex":"#FF0000"}"##)
        let marker = try #require(response.marker)
        #expect(marker.comment == "Check audio\nTighten this" && marker.color == .init(r: 1, g: 0, b: 0, a: 1))
    }

    @Test func typedTimecodesParseWithCore() {
        var engine = Engine()
        let response = engine.handle(line: #"{"id":1,"command":"parseTimecodes","fps":30,"texts":["00:00:01:15","nope"]}"#)
        #expect(response.frames == [45, nil])
    }
}
