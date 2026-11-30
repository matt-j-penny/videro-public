import Foundation

extension ToolExecutor {
    func manageExports(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        let request = try ExportTools.manageExportsRequest(args)
        let projectJobs = exportQueue.jobs(for: editor.exportQueueProjectID)
        switch request {
        case .list:
            let waitingIDs = exportQueue.jobs.filter { $0.status == .waiting }.map(\.id)
            return .ok(try ExportTools.listReply(projectJobs.map { job in
                job.summary(queuePosition: waitingIDs.firstIndex(of: job.id).map { $0 + 1 })
            }))
        case .cancel(let rawID):
            let job = UUID(uuidString: rawID).flatMap { id in projectJobs.first { $0.id == id } }
            return .ok(try ExportTools.cancelReply(job?.summary(queuePosition: nil)) {
                guard let job else { return false }
                return exportQueue.cancel(job.id)
            })
        }
    }

    func exportProject(_ editor: EditorViewModel, _ args: [String: Any]) async throws -> ToolResult {
        let request = try ExportTools.exportProjectRequest(editor.agentProjectState, args)
        guard let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else {
            throw ToolError("export_project: Downloads folder not found")
        }
        let projectName = editor.projectURL?.deletingPathExtension().lastPathComponent ?? Project.defaultProjectName
        let outputURL = try ExportTools.destination(
            for: request, projectName: projectName, downloads: downloads,
            isReserved: { exportQueue.isDestinationReserved($0) }
        )

        let submission: ExportQueueSubmission
        let warnings = ExportTools.nestWarnings(request) { editor.timeline(for: $0) }
        if let timeline = request.timeline {
            submission = try exportQueue.enqueueVideo(
                timeline: timeline,
                resolver: editor.mediaResolver,
                resolveTimeline: editor.timelineResolver(),
                format: request.format,
                resolution: request.resolution,
                fcpxmlTarget: request.fcpxmlTarget,
                missingMediaRefs: editor.missingMediaRefs,
                outputURL: outputURL,
                source: .agent,
                projectID: editor.exportQueueProjectID,
                analyticsProjectID: editor.projectId,
                warnings: warnings
            )
        } else {
            submission = try exportQueue.enqueueVideroProject(
                projectFile: editor.projectFileSnapshot(),
                manifest: editor.mediaManifest,
                sourceProjectURL: editor.projectURL,
                outputURL: outputURL,
                source: .agent,
                projectID: editor.exportQueueProjectID,
                analyticsProjectID: editor.projectId
            )
        }
        return .ok(try ExportTools.exportReceipt(
            request,
            submission: ExportSubmission(jobId: submission.jobID.uuidString, started: submission.started, queuePosition: submission.queuePosition),
            path: outputURL.path,
            warnings: warnings
        ))
    }
}

private extension ExportJob {
    func summary(queuePosition: Int?) -> ExportJobSummary {
        ExportJobSummary(
            jobId: id.uuidString, filename: filename, path: outputURL.path, status: status, progress: progress,
            queuePosition: queuePosition, error: error, warnings: warnings, videroReport: videroReport
        )
    }
}
