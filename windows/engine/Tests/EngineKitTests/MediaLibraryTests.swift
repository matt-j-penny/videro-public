import Foundation
import Testing
@testable import EngineKit
import VideroCore

/// Answers the engine's probeMedia callbacks from `probes` and writes mattes as one byte.
final class StubHost {
    var probes: [String: [String: Any]] = [:]
    private var pending: [String] = []

    var link: HostLink {
        HostLink(
            send: { [self] data in
                let callback = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
                var reply: [String: Any] = [:]
                if callback["callback"] as? String == "writeMatte", let path = callback["path"] as? String {
                    let url = URL(fileURLWithPath: path)
                    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? Data([1]).write(to: url)
                } else {
                    reply["probes"] = (callback["paths"] as? [String] ?? []).map { path in
                        (probes[Self.key(path)] ?? [:]).merging(["path": path]) { $1 }
                    }
                }
                pending.append(String(decoding: try! JSONSerialization.data(withJSONObject: reply), as: UTF8.self))
            },
            receive: { [self] in pending.isEmpty ? nil : pending.removeFirst() }
        )
    }

    /// Probes are keyed by resolved path, since folder scans report /private/var for /var.
    static func key(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }
}

@Suite("Engine media library")
struct MediaLibraryTests {
    struct Fixture {
        let dir: URL
        let host = StubHost()
        var engine: Engine
        var timelineId = ""

        init() throws {
            dir = FileManager.default.temporaryDirectory.appendingPathComponent("library-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            engine = Engine(host: host.link)
            timelineId = send("newProject", ["path": dir.appendingPathComponent("P.videro").path]).project!.activeTimelineId
        }

        /// A video with sound, probed as 2 seconds at 640 × 360.
        func video(_ relativePath: String) throws -> String {
            let url = dir.appendingPathComponent(relativePath)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([0]).write(to: url)
            host.probes[StubHost.key(url.path)] = ["durationSeconds": 2.0, "hasAudio": true, "width": 640, "height": 360, "fps": 25.0]
            return url.path
        }

        @discardableResult
        mutating func send(_ command: String, _ fields: [String: Any] = [:]) -> EngineResponse {
            var all = fields
            all["id"] = 1
            all["command"] = command
            return engine.handle(line: String(decoding: try! JSONSerialization.data(withJSONObject: all), as: UTF8.self))
        }

        func remove() { try? FileManager.default.removeItem(at: dir) }
    }

    @Test func importingAFolderTreeIsOneUndoStepNamedWithoutExtensions() throws {
        var f = try Fixture()
        defer { f.remove() }
        let root = try f.video("Shoot/A.mov")
        _ = try f.video("Shoot/Day 2/B.mp4")
        try Data().write(to: f.dir.appendingPathComponent("notes.txt"))

        let imported = f.send("importMedia", ["paths": [f.dir.appendingPathComponent("Shoot").path, f.dir.appendingPathComponent("notes.txt").path]])
        #expect(imported.editState?.undoActionName == "Import Media" && f.engine.history.undoStack.count == 1)
        #expect(imported.skippedPaths?.map(\.path) == ["notes.txt"])
        let project = try #require(imported.project)
        #expect(project.folders.map(\.name) == ["Shoot", "Day 2"] && project.folders[1].parentFolderId == project.folders[0].id)
        #expect(project.media.map(\.name) == ["A", "B"] && project.media.map(\.folderId) == [project.folders[0].id, project.folders[1].id])
        let source = try #require(f.engine.manifest.entries.first?.source)
        #expect(source == .external(absolutePath: StubHost.key(root)))

        let undone = f.send("undo")
        #expect(undone.project?.media.isEmpty == true && undone.project?.folders.isEmpty == true)
    }

    @Test func subtitleFilesImportLastingUntilTheirLastCue() throws {
        var f = try Fixture()
        defer { f.remove() }
        let srt = f.dir.appendingPathComponent("Interview.srt"), broken = f.dir.appendingPathComponent("Broken.vtt")
        try Data("1\n00:00:01,000 --> 00:00:04,500\nHello.\n".utf8).write(to: srt)
        try Data("00:00.000 --> 00:01.000\nNo header.".utf8).write(to: broken)

        let imported = f.send("importMedia", ["paths": [srt.path, broken.path]])
        let media = try #require(imported.project?.media)
        #expect(media.map(\.name) == ["Interview"] && media[0].type == "subtitle" && media[0].durationSeconds == 4.5)
        #expect(imported.skippedPaths?.map(\.reason) == ["unreadable"] && f.engine.history.undoStack.count == 1)
        let placed = f.send("addToTimeline", ["timelineId": f.timelineId, "mediaIds": [media[0].id], "frame": 0])
        #expect(placed.error == "refused")
    }

    @Test func deletingAFolderTakesItsMediaAndClipsInOneUndoStep() throws {
        var f = try Fixture()
        defer { f.remove() }
        let folderId = try #require(f.send("createFolder").library?.folderId)
        f.send("renameFolder", ["folderId": folderId, "name": "B-roll"])
        let mediaId = try #require(f.send("importMedia", ["paths": [try f.video("a.mov")], "folderId": folderId]).library?.mediaIds?.first)
        f.send("addToTimeline", ["timelineId": f.timelineId, "mediaIds": [mediaId], "frame": 0])
        let steps = f.engine.history.undoStack.count

        let deleted = f.send("deleteMediaItems", ["folderIds": [folderId]])
        #expect(deleted.editState?.undoActionName == "Delete Folder" && f.engine.history.undoStack.count == steps + 1)
        #expect(deleted.project?.media.isEmpty == true && deleted.project?.timelines[0].tracks.isEmpty == true)

        let restored = f.send("undo")
        #expect(restored.project?.folders.map(\.name) == ["B-roll"] && restored.project?.media.map(\.folderId) == [folderId])
        #expect(restored.project?.timelines[0].tracks.flatMap(\.clips).count == 2)
    }

    @Test func theLastTimelineIsNeverDeleted() throws {
        var f = try Fixture()
        defer { f.remove() }
        let refused = f.send("deleteMediaItems", ["timelineIds": [f.timelineId]])
        #expect(refused.error == "refused" && refused.message == MediaLibraryDeletion.lastTimelineRefusal)
        #expect(f.engine.history.undoStack.isEmpty)
    }

    @Test func foldersRoundTripThroughTheProjectFileAsTheMacStoresThem() throws {
        var f = try Fixture()
        defer { f.remove() }
        let outer = try #require(f.send("createFolder").library?.folderId)
        let inner = try #require(f.send("createFolder", ["folderId": outer]).library?.folderId)
        let mediaId = try #require(f.send("importMedia", ["paths": [try f.video("a.mov")]]).library?.mediaIds?.first)
        let moved = f.send("moveToFolder", ["mediaIds": [mediaId], "timelineIds": [f.timelineId], "folderId": inner])
        #expect(moved.editState?.undoActionName == "Move to Folder")
        #expect(f.send("moveToFolder", ["folderIds": [outer], "folderId": inner]).changed == false)
        f.send("save")

        let package = f.dir.appendingPathComponent("P.videro")
        let manifest = try JSONDecoder().decode(MediaManifest.self, from: Data(contentsOf: package.appendingPathComponent(ProjectPackage.manifestFilename)))
        #expect(manifest == f.engine.manifest)
        var reopened = Engine()
        let project = try #require(reopened.handle(line: #"{"id":1,"command":"open","path":"\#(package.path)"}"#).project)
        #expect(project.folders == [MediaFolder(id: outer, name: "New Folder"), MediaFolder(id: inner, name: "New Folder", parentFolderId: outer)])
        #expect(project.media.map(\.folderId) == [inner] && project.timelines.map(\.folderId) == [inner])
    }

    @Test func aSegmentPlacesThatStretchOfTheSource() throws {
        var f = try Fixture()
        defer { f.remove() }
        let mediaId = try #require(f.send("importMedia", ["paths": [try f.video("a.mov")]]).library?.mediaIds?.first)
        let added = f.send("addToTimeline", ["timelineId": f.timelineId, "mediaIds": [mediaId], "frame": 0, "segments": [mediaId: [0.5, 1.5]]])
        let clip = try #require(f.engine.file?.timelines[0].tracks[0].clips.first)
        #expect(added.ok && clip.durationFrames == 30 && clip.trimStartFrame == 15)
        #expect(f.send("addToTimeline", ["timelineId": f.timelineId, "mediaIds": [mediaId], "frame": 0, "segments": [mediaId: [2, 1]]]).error == "invalid_request")
    }

    @Test func aMatteIsWrittenIntoTheProjectAndAddedAsOneStep() throws {
        var f = try Fixture()
        defer { f.remove() }
        let size = try #require(f.send("matteSize", ["timelineId": f.timelineId, "aspect": "9:16"]).library)
        let made = f.send("createMatte", ["timelineId": f.timelineId, "aspect": "9:16", "hex": "#FF0000"])
        let entry = try #require(f.engine.manifest.entries.first)
        #expect(made.editState?.undoActionName == "Create Matte" && entry.name == "Matte · 9:16")
        #expect((entry.sourceWidth, entry.sourceHeight) == (size.width, size.height) && entry.type == .image)
        guard case .project(let path) = entry.source else { Issue.record("matte outside the project"); return }
        #expect(path.hasPrefix("media/matte-") && path.hasSuffix(".png"))
    }
}
