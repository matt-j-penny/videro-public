import Foundation
import Testing
@testable import EngineKit
import VideroCore

/// The app's export queue as the engine sees it: records each enqueued job, or refuses them all.
private final class QueueHost {
    var enqueued: [[String: Any]] = []
    var refusal: String?
    private var pending: [String] = []

    var link: HostLink {
        HostLink(
            send: { [self] data in
                let callback = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
                let reply: [String: Any]
                switch callback["callback"] as? String {
                case "enqueueExport":
                    enqueued.append(callback["job"] as? [String: Any] ?? [:])
                    reply = refusal.map { ["error": $0] } ?? ["jobId": "JOB", "started": true, "queuePosition": 0]
                case "exportJobs": reply = ["jobs": []]
                default: reply = ["timecodes": [:]]
                }
                pending.append(String(decoding: try! JSONSerialization.data(withJSONObject: reply), as: UTF8.self))
            },
            receive: { [self] in pending.isEmpty ? nil : pending.removeFirst() }
        )
    }
}

@Suite("Engine exports")
struct ExportTests {
    @Test func videoExportsQueueAFrozenTimelineWithTheSheetsEncodingRules() throws {
        let host = QueueHost()
        var fixture = try AgentToolTests.Fixture(host: host.link)
        defer { fixture.remove() }
        let response = fixture.call("export_project", ["codec": "H.265", "outputPath": fixture.url.deletingLastPathComponent().appendingPathComponent("out.mp4").path])
        #expect(response.toolResult?.isError != true)
        let job = try #require(host.enqueued.first)
        let video = try #require(job["video"] as? [String: Any])
        #expect(job["kind"] as? String == "video" && job["source"] as? String == "agent")
        #expect(video["codec"] as? String == "h265" && video["hdrTransfer"] == nil)
        #expect(video["totalFrames"] as? Int == 300 && video["fps"] as? Int == 30 && (video["bitRate"] as? Int ?? 0) > 0)
        let snapshotId = try #require(video["snapshotId"] as? String)
        #expect(fixture.engine.exportSnapshots[snapshotId]?.timeline.totalFrames == 300)
        _ = fixture.engine.handle(line: AgentToolTests.Fixture.line(["id": 3, "command": "releaseExport", "snapshotId": snapshotId]))
        #expect(fixture.engine.exportSnapshots.isEmpty)
    }

    @Test func aRefusedVideoExportReleasesItsSnapshot() throws {
        let host = QueueHost()
        host.refusal = "An export to out.mp4 is already waiting or in progress."
        var fixture = try AgentToolTests.Fixture(host: host.link)
        defer { fixture.remove() }
        let response = fixture.call("export_project", ["outputPath": fixture.url.deletingLastPathComponent().appendingPathComponent("out.mp4").path])
        #expect(response.toolResult?.isError == true)
        #expect(fixture.engine.exportSnapshots.isEmpty)
    }

    @Test func timelineExportsCarryTheirDocument() throws {
        let host = QueueHost()
        var fixture = try AgentToolTests.Fixture(host: host.link)
        defer { fixture.remove() }
        _ = fixture.call("export_project", ["mode": "fcpxml", "outputPath": fixture.url.deletingLastPathComponent().appendingPathComponent("cut.fcpxml").path])
        let job = try #require(host.enqueued.first)
        #expect(job["kind"] as? String == "document" && job["video"] == nil)
        #expect((job["contents"] as? String)?.contains("<fcpxml version=\"1.10\"") == true)
    }
}
