import Foundation
import Testing
@testable import EngineKit
import VideroCore

/// A host whose probe reports every file as a 2-second 640×360 video with sound, unless told it can't read it.
private final class ProbeHost {
    var probed: [[String]] = []
    var unreadable = false
    private var pending: [String] = []

    var link: HostLink {
        HostLink(
            send: { [self] data in
                let callback = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
                let paths = callback["paths"] as? [String] ?? []
                probed.append(paths)
                let probes = paths.map { path -> [String: Any] in
                    unreadable ? ["path": path, "hasAudio": false]
                        : ["path": path, "durationSeconds": 2.0, "hasAudio": true, "width": 640, "height": 360, "fps": 25.0]
                }
                pending.append(String(decoding: try! JSONSerialization.data(withJSONObject: ["probes": probes]), as: UTF8.self))
            },
            receive: { [self] in pending.isEmpty ? nil : pending.removeFirst() }
        )
    }
}

@Suite("Engine import_media")
struct ImportToolTests {
    private func json(_ response: EngineResponse) throws -> [String: Any] {
        let text = try #require(response.toolResult?.text)
        return try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    @Test func pathImportProbesThroughTheHostAndReferencesTheFile() throws {
        let host = ProbeHost()
        var fixture = try AgentToolTests.Fixture(host: host.link)
        defer { fixture.remove() }
        let clip = FileManager.default.temporaryDirectory.appendingPathComponent("render-\(UUID().uuidString).mp4")
        try Data([0]).write(to: clip)
        defer { try? FileManager.default.removeItem(at: clip) }

        let response = fixture.call("import_media", ["source": ["path": clip.path], "name": "Lower third", "folder": "Templates/Renders"])
        let receipt = try json(response)
        #expect(receipt["status"] as? String == "ready" && receipt["type"] as? String == "video" && receipt["name"] as? String == "Lower third")
        #expect(receipt["note"] as? String == Engine.importIsNotUndoableNote)
        #expect(response.changed == true && response.editState?.edited == true)
        #expect(host.probed == [[clip.path]])
        let entry = try #require(fixture.engine.manifest.entries.last)
        #expect(entry.source == .external(absolutePath: clip.standardizedFileURL.path))
        #expect((entry.duration, entry.sourceWidth, entry.sourceHeight, entry.hasAudio) == (2, 640, 360, true))
        #expect(FolderPaths.pathString(entry.folderId, folders: fixture.engine.manifest.folders) == "Templates/Renders")
        let media = try json(fixture.call("get_media", ["ids": [entry.id]]))
        #expect((media["assets"] as? [[String: Any]])?.first?["folder"] as? String == "Templates/Renders")
    }

    @Test func bytesAreWrittenIntoTheProjectMediaFolder() throws {
        let host = ProbeHost()
        var fixture = try AgentToolTests.Fixture(host: host.link)
        defer { fixture.remove() }
        let response = fixture.call("import_media", ["source": ["bytes": Data("png".utf8).base64EncodedString(), "mimeType": "image/png"]])
        #expect(try json(response)["type"] as? String == "image")
        let entry = try #require(fixture.engine.manifest.entries.last)
        guard case .project(let relativePath) = entry.source else { Issue.record("expected project media, got \(entry.source)"); return }
        #expect(relativePath.hasPrefix("media/imported-") && relativePath.hasSuffix(".png"))
        #expect(FileManager.default.contents(atPath: fixture.url.appendingPathComponent(relativePath).path) == Data("png".utf8))
    }

    @Test func unreadableBytesAreRemovedWithoutAnEntry() throws {
        let host = ProbeHost()
        host.unreadable = true
        var fixture = try AgentToolTests.Fixture(host: host.link)
        defer { fixture.remove() }
        let response = fixture.call("import_media", ["source": ["bytes": Data("mp4".utf8).base64EncodedString(), "mimeType": "video/mp4"]])
        #expect(response.toolResult?.isError == true && response.changed != true)
        #expect(fixture.engine.manifest.entries.count == 1)
        let media = try FileManager.default.contentsOfDirectory(atPath: fixture.url.appendingPathComponent("media").path)
        #expect(media == ["talk.m4a"])
    }

    @Test(arguments: [
        (#"{"url":"https://example.com/a.mp4"}"#, "source.url isn't available"),
        (##"{"matte":{"hex":"#000000"}}"##,"source.matte isn't available"),
        (#"{"path":"/definitely/missing.mp4"}"#, "File not found"),
        (#"{"path":"/definitely/missing.mp4","url":"https://example.com/a.mp4"}"#, "exactly one"),
        (#"{"bytes":"AAAA"}"#, "mimeType is required"),
        (#"{"bytes":"AAAA","mimeType":"application/x-subrip"}"#, "subtitle files can't be imported"),
    ])
    func refusalsAreToolErrorsWithoutAnImport(sourceJSON: String, message: String) throws {
        let source = try #require(JSONSerialization.jsonObject(with: Data(sourceJSON.utf8)) as? [String: Any])
        let host = ProbeHost()
        var fixture = try AgentToolTests.Fixture(host: host.link)
        defer { fixture.remove() }
        let response = fixture.call("import_media", ["source": source])
        #expect(response.toolResult?.isError == true)
        #expect(response.toolResult?.text.contains(message) == true, "\(response.toolResult?.text ?? "")")
        #expect(host.probed.isEmpty && fixture.engine.manifest.entries.count == 1)
    }

    @Test func aFolderPathIsRefusedClearly() throws {
        let host = ProbeHost()
        var fixture = try AgentToolTests.Fixture(host: host.link)
        defer { fixture.remove() }
        let response = fixture.call("import_media", ["source": ["path": fixture.url.appendingPathComponent("media").path]])
        #expect(response.toolResult?.text.contains("importing a folder isn't available") == true)
    }
}

@Suite("Engine probe callback")
struct ProbeCallbackTests {
    @Test func probeMediaWritesOneCallbackAndReadsTheProbes() throws {
        var sent = Data()
        let link = HostLink(send: { sent.append($0) }, receive: { #"{"probes":[{"path":"/a.mp4","durationSeconds":3,"hasAudio":true}]}"# })
        let probes = try link.probeMedia(["/a.mp4"], requestId: 4)
        #expect(probes.first?.durationSeconds == 3)
        let callback = try #require(JSONSerialization.jsonObject(with: sent) as? [String: Any])
        #expect(callback["callback"] as? String == "probeMedia" && callback["id"] as? Int == 4 && callback["paths"] as? [String] == ["/a.mp4"])
    }

    @Test func probesForOtherFilesAreRefused() {
        let link = HostLink(send: { _ in }, receive: { #"{"probes":[]}"# })
        #expect(throws: ToolError.self) { try link.probeMedia(["/a.mp4"], requestId: 1) }
    }
}
