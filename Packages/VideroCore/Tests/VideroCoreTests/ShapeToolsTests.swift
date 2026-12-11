import Foundation
import Testing
import VideroCore

@Suite("Shape clips and the add_shapes / update_shapes tools")
struct ShapeToolsTests {
    private func project(tracks: [Track] = [], width: Int = 1920, height: Int = 1080) -> AgentProjectState {
        let timeline = Timeline(name: "Main", width: width, height: height, tracks: tracks)
        return AgentProjectState(timeline: timeline, timelines: [timeline], currentFrame: 0, multicamGroups: [],
                                 media: [], manifest: MediaManifest(), ripplesMarkers: true)
    }

    private func entry(_ kind: String = "rectangle", _ frames: Range<Int> = 0..<60, _ extra: [String: Any] = [:]) -> [String: Any] {
        ["kind": kind, "startFrame": frames.lowerBound, "endFrame": frames.upperBound].merging(extra) { $1 }
    }

    private func shapes(_ timeline: Timeline) -> [[Clip]] {
        timeline.tracks.map { $0.clips.filter { $0.mediaType == .shape } }
    }

    @Test func entriesWithoutATrackStackInPaintOrderOnNewTopTracks() throws {
        let footage = Track(type: .video, clips: [Clip(mediaRef: "a", startFrame: 0, durationFrames: 90)])
        let edit = try ShapeTools.addShapes(project(tracks: [footage]), ["entries": [
            entry("rectangle", 0..<60, ["fill": "#111111"]),
            entry("ellipse", 30..<60, ["fill": "#222222"]),
            entry("line", 60..<90, ["from": [0.1, 0.5], "to": [0.9, 0.5]]),
        ]])
        let tracks = edit.timeline.tracks
        #expect(tracks.count == 3)
        #expect(tracks[0].clips.map(\.shape?.kind) == [.ellipse])
        #expect(tracks[1].clips.map(\.shape?.kind) == [.rectangle, .line])
        #expect(tracks[2].clips.map(\.mediaRef) == ["a"])
        #expect(tracks[0].clips[0].sourceClipType == .shape)
    }

    @Test func explicitTracksOverwriteWhatTheShapeCovers() throws {
        let footage = Track(type: .video, clips: [Clip(id: "v", mediaRef: "a", startFrame: 0, durationFrames: 90)])
        let edit = try ShapeTools.addShapes(project(tracks: [footage]), ["entries": [entry("rectangle", 30..<60, ["trackIndex": 0])]])
        let clips = edit.timeline.tracks[0].clips
        #expect(edit.timeline.tracks.count == 1)
        #expect(clips.map(\.startFrame) == [0, 30, 60])
        #expect(clips[1].mediaType == .shape)
    }

    @Test func lineIsABarBetweenItsTwoPoints() throws {
        let edit = try ShapeTools.addShapes(project(), ["entries": [
            entry("line", 0..<30, ["from": [0.5, 0.25], "to": [0.5, 0.75], "thickness": 27]),
        ]])
        let clip = try #require(edit.timeline.tracks.first?.clips.first)
        #expect(abs(clip.transform.width - 540.0 / 1920.0) < 1e-9)
        #expect(abs(clip.transform.height - 27.0 / 1080.0) < 1e-9)
        #expect(abs(clip.transform.rotation - 90) < 1e-9)
        #expect(clip.transform.centerX == 0.5 && clip.transform.centerY == 0.5)
        #expect(clip.shape?.drawsStroke == false)
    }

    @Test func oneSidedSizeIsSquareInPixels() throws {
        let edit = try ShapeTools.addShapes(project(), ["entries": [
            entry("ellipse", 0..<30, ["width": 0.1, "x": 0.2, "y": 0.8, "opacity": 0.5]),
        ]])
        let clip = try #require(edit.timeline.tracks.first?.clips.first)
        #expect(abs(clip.transform.width * 1920 - clip.transform.height * 1080) < 1e-9)
        #expect(clip.transform.centerX == 0.2 && clip.transform.centerY == 0.8)
        #expect(clip.opacity == 0.5)
    }

    @Test func strokeDefaultsItsWidthAndFillCanBeNone() throws {
        let edit = try ShapeTools.addShapes(project(), ["entries": [
            entry("rectangle", 0..<30, ["fill": "none", "stroke": "#FF0000", "cornerRadius": 1]),
        ]])
        let shape = try #require(edit.timeline.tracks.first?.clips.first?.shape)
        #expect(shape.fillColor == nil)
        #expect(shape.strokeColor == TextStyle.RGBA(r: 1, g: 0, b: 0, a: 1))
        #expect(shape.strokeWidth == 4)
        #expect(shape.cornerRadius == 1)
    }

    @Test(arguments: [
        ["kind": "triangle", "startFrame": 0, "endFrame": 30],
        ["kind": "rectangle", "startFrame": 30, "endFrame": 30],
        ["kind": "rectangle", "startFrame": -1, "endFrame": 30],
        ["kind": "rectangle", "startFrame": 0.5, "endFrame": 30],
        ["kind": "rectangle", "startFrame": 0, "endFrame": 30, "width": 0],
        ["kind": "rectangle", "startFrame": 0, "endFrame": 30, "width": "0.5"],
        ["kind": "rectangle", "startFrame": 0, "endFrame": 30, "x": 9],
        ["kind": "rectangle", "startFrame": 0, "endFrame": 30, "fill": "none"],
        ["kind": "rectangle", "startFrame": 0, "endFrame": 30, "fill": "red"],
        ["kind": "rectangle", "startFrame": 0, "endFrame": 30, "strokeWidth": 4],
        ["kind": "rectangle", "startFrame": 0, "endFrame": 30, "from": [0, 0], "to": [1, 1]],
        ["kind": "rectangle", "startFrame": 0, "endFrame": 30, "trackIndex": 3],
        ["kind": "rectangle", "startFrame": 0, "endFrame": 30, "colour": "#fff"],
        ["kind": "ellipse", "startFrame": 0, "endFrame": 30, "cornerRadius": 0.5],
        ["kind": "line", "startFrame": 0, "endFrame": 30],
        ["kind": "line", "startFrame": 0, "endFrame": 30, "from": [0.5, 0.5], "to": [0.5, 0.5]],
        ["kind": "line", "startFrame": 0, "endFrame": 30, "from": [0, 0], "to": [1, 1], "stroke": "#000"],
        ["kind": "line", "startFrame": 0, "endFrame": 30, "from": [0, 0], "to": [1, 1], "width": 0.5],
    ] as [[String: any Sendable]])
    func invalidEntriesAreRefused(entry: [String: any Sendable]) {
        #expect(throws: ToolError.self) {
            try ShapeTools.addShapes(project(), ["entries": [entry as [String: Any]]])
        }
    }

    @Test func mixedOrClashingTracksAreRefused() {
        let tracks = [Track(type: .video), Track(type: .audio)]
        #expect(throws: ToolError.self) {
            try ShapeTools.addShapes(project(tracks: tracks), ["entries": [entry("rectangle", 0..<30, ["trackIndex": 0]), entry()]])
        }
        #expect(throws: ToolError.self) {
            try ShapeTools.addShapes(project(tracks: tracks), ["entries": [
                entry("rectangle", 0..<30, ["trackIndex": 0]), entry("ellipse", 20..<40, ["trackIndex": 0]),
            ]])
        }
        #expect(throws: ToolError.self) {
            try ShapeTools.addShapes(project(tracks: tracks), ["entries": [entry("rectangle", 0..<30, ["trackIndex": 1])]])
        }
    }

    @Test func updatePatchesOnlyWhatItNames() throws {
        let added = try ShapeTools.addShapes(project(), ["entries": [
            entry("rectangle", 0..<30, ["fill": "#0000FF", "stroke": "#FFFFFF", "strokeWidth": 6, "cornerRadius": 0.4]),
        ]]).timeline
        let id = try #require(added.tracks.first?.clips.first?.id)
        var state = project()
        state.timeline = added

        let recoloured = try ShapeTools.updateShapes(state, ["clipIds": [id], "fill": "#00FF00"]).timeline
        let shape = try #require(recoloured.clip(id: id)?.shape)
        #expect(shape.fillColor == TextStyle.RGBA(r: 0, g: 1, b: 0, a: 1))
        #expect(shape.strokeWidth == 6 && shape.cornerRadius == 0.4)

        let ellipse = try ShapeTools.updateShapes(state, ["clipIds": [id], "kind": "ellipse"]).timeline
        #expect(ellipse.clip(id: id)?.shape?.cornerRadius == 0)

        let line = try ShapeTools.updateShapes(state, ["clipIds": [id], "kind": "line"]).timeline
        #expect(line.clip(id: id)?.shape?.strokeColor == nil)

        let unstroked = try ShapeTools.updateShapes(state, ["clipIds": [id], "stroke": "none"]).timeline
        #expect(unstroked.clip(id: id)?.shape?.drawsStroke == false)
    }

    @Test func updateRefusesNonShapesEmptyPatchesAndInvisibleResults() throws {
        let text = Clip(id: "t", mediaRef: "", mediaType: .text, sourceClipType: .text, startFrame: 0, durationFrames: 30)
        let shape = Clip(id: "s", mediaRef: "", mediaType: .shape, sourceClipType: .shape, startFrame: 0, durationFrames: 30, shape: ClipShape())
        let state = project(tracks: [Track(type: .video, clips: [text]), Track(type: .video, clips: [shape])])
        #expect(throws: ToolError.self) { try ShapeTools.updateShapes(state, ["clipIds": ["t"], "fill": "#000"]) }
        #expect(throws: ToolError.self) { try ShapeTools.updateShapes(state, ["clipIds": ["s"]]) }
        #expect(throws: ToolError.self) { try ShapeTools.updateShapes(state, ["clipIds": ["s"], "fill": "none"]) }
        #expect(throws: ToolError.self) { try ShapeTools.updateShapes(state, ["clipIds": ["s", "missing"], "fill": "#000"]) }
    }

    @Test func shapeClipsSurviveAProjectRoundTrip() throws {
        let clip = Clip(
            mediaRef: "", mediaType: .shape, sourceClipType: .shape, startFrame: 3, durationFrames: 9,
            shape: ClipShape(kind: .ellipse, fillColor: nil, strokeColor: .init(r: 0, g: 0, b: 0, a: 0.5), strokeWidth: 3)
        )
        let decoded = try JSONDecoder().decode(Clip.self, from: JSONEncoder().encode(clip))
        #expect(decoded == clip)
    }

    @Test func shapesTrimFreelyKeyframeScaleAndRefuseCropAndRetiming() {
        let clip = Clip(mediaRef: "", mediaType: .shape, sourceClipType: .shape, startFrame: 0, durationFrames: 30, shape: ClipShape())
        #expect(clip.hasUnboundedSource)
        #expect(clip.supportsKeyframes(for: .scale) && clip.supportsKeyframes(for: .position))
        #expect(!clip.supportsKeyframes(for: .crop))
    }
}
