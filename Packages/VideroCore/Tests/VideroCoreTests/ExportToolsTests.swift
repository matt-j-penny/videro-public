import Foundation
import Testing
@testable import VideroCore

@Suite("Export tools")
struct ExportToolsTests {
    private func project(frames: Int = 30) -> AgentProjectState {
        var timeline = Timeline()
        if frames > 0 {
            timeline.tracks = [Track(type: .video, clips: [Clip(mediaRef: "m", mediaType: .video, startFrame: 0, durationFrames: frames)])]
        }
        return AgentProjectState(timeline: timeline, timelines: [timeline], currentFrame: 0, multicamGroups: [],
                                 media: [], manifest: MediaManifest(), ripplesMarkers: true)
    }

    @Test(arguments: [
        (OutputColorSpace.rec709, ExportFormat.h265, HDRTransfer?.none),
        (.rec2100PQ, .h265, .pq),
        (.rec2100HLG, .h264, nil),
        (.rec709, .hevcHDR, .hlg),
        (.rec2100PQ, .hevcHDR, .pq),
        (.rec2100PQ, .prores, nil),
    ])
    func hdrFollowsTheTimelineOnlyForHEVC(colorSpace: OutputColorSpace, format: ExportFormat, transfer: HDRTransfer?) {
        #expect(format.hdrTransfer(for: colorSpace) == transfer)
    }

    @Test func videoDefaultsToH264AtTimelineSize() throws {
        let request = try ExportTools.exportProjectRequest(project(), [:])
        #expect(request.mode == .video)
        #expect(request.format == .h264)
        #expect(request.resolution == .matchTimeline)
        #expect(request.overwrite)
        #expect(request.timeline != nil)
    }

    @Test(arguments: [
        (["mode": "xml", "codec": "H.264"], "export_project: codec only applies to video mode"),
        (["mode": "videro", "timelineId": "x"], "export_project: timelineId doesn't apply to videro mode — the package carries every timeline"),
        (["codec": "VP9"], "export_project: codec must be H.264, H.265, or ProRes"),
        (["mode": "fcpxml", "fcpxmlTarget": "premiere"], "export_project: fcpxmlTarget must be 'resolve' or 'fcp'"),
    ])
    func refusesUnsupportedCombinations(args: [String: String], message: String) {
        do {
            _ = try ExportTools.exportProjectRequest(project(), args)
            Issue.record("expected a refusal")
        } catch let error as ToolError {
            #expect(error.message == message)
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test func emptyTimelinesDoNotRenderButStillPackage() throws {
        #expect(throws: (any Error).self) { try ExportTools.exportProjectRequest(project(frames: 0), [:]) }
        #expect(try ExportTools.exportProjectRequest(project(frames: 0), ["mode": "videro"]).timeline == nil)
    }

    @Test func outputPathsMustCarryTheModeExtension() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("export-tools-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fcpxml = try ExportTools.exportProjectRequest(project(), ["mode": "fcpxml", "outputPath": directory.appendingPathComponent("cut").path])
        let url = try ExportTools.destination(for: fcpxml, projectName: "P", downloads: directory, isReserved: { _ in false })
        #expect(url.lastPathComponent == "cut.fcpxml")
        let wrong = try ExportTools.exportProjectRequest(project(), ["codec": "ProRes", "outputPath": directory.appendingPathComponent("cut.mp4").path])
        #expect(throws: (any Error).self) { try ExportTools.destination(for: wrong, projectName: "P", downloads: directory, isReserved: { _ in false }) }
    }

    @Test func downloadsNamesSkipReservedAndExistingFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("export-tools-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data().write(to: directory.appendingPathComponent("P.mp4"))
        let request = try ExportTools.exportProjectRequest(project(), [:])
        let url = try ExportTools.destination(for: request, projectName: "P", downloads: directory) { $0.lastPathComponent == "P 2.mp4" }
        #expect(url.lastPathComponent == "P 3.mp4")
    }

    @Test(arguments: [
        (ExportJobStatus.waiting, true, "removed", true),
        (.exporting, true, "canceling", true),
        (.exporting, false, "rendering", false),
        (.completed, true, "completed", false),
    ])
    func cancelReportsWhatTheQueueDid(status: ExportJobStatus, accepts: Bool, reported: String, requested: Bool) throws {
        let job = ExportJobSummary(jobId: UUID().uuidString, filename: "a.mp4", path: "/a.mp4", status: status, progress: 0.5,
                                   queuePosition: nil, error: nil, warnings: [], videroReport: nil)
        let reply = try ExportTools.cancelReply(job) { accepts }
        let json = try #require(try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
        #expect(json["status"] as? String == reported)
        #expect(json["cancellationRequested"] as? Bool == requested)
    }

    @Test func manageExportsNeedsAJobIdOnlyToCancel() throws {
        #expect(throws: (any Error).self) { try ExportTools.manageExportsRequest(["action": "list", "jobId": UUID().uuidString]) }
        #expect(throws: (any Error).self) { try ExportTools.manageExportsRequest(["action": "cancel", "jobId": "nope"]) }
        guard case .list = try ExportTools.manageExportsRequest(["action": "list"]) else { Issue.record("expected list"); return }
    }
}
