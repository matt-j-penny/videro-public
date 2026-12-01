import Foundation

extension ToolExecutor {
    func addCaptions(_ editor: EditorViewModel, _ args: [String: Any]) async throws -> ToolResult {
        var args = args
        if args["subtitleMediaRef"] == nil, let brand = EditingProfileStore.shared.activeProfile?.brand {
            args = brand.filling(args, font: brand.bodyFont)
        }
        let project = editor.agentProjectState
        let request = try CaptionTools.request(project, args)
        guard let scope = request.scope else {
            guard case .subtitle(let mediaRef) = request.source else { throw ToolError("add_captions: nothing to caption.") }
            return try await addCaptions(fromSubtitle: mediaRef, editor: editor)
        }
        let timelineId = editor.activeTimelineId
        let locale = try await Self.parseLocale(args, path: "add_captions")
        let results = try await editor.captionTranscripts(
            for: scope.targets(in: project), censorProfanity: request.censorProfanity, locale: locale
        )
        try Task.checkCancellation()
        guard editor.captionPreparationIsCurrent(timelineId: timelineId, snapshot: project.timeline) else {
            throw EditorViewModel.CaptionError.timelineChanged
        }
        let input = try CaptionTools.specInput(project, request, transcripts: TranscriptSet(results: results, skipped: []))
        let specs = try await EditorViewModel.captionSpecs(input)
        try Task.checkCancellation()
        guard editor.captionPreparationIsCurrent(timelineId: timelineId, snapshot: project.timeline) else {
            throw EditorViewModel.CaptionError.timelineChanged
        }
        return apply(try CaptionTools.captionEdit(project, request, specs: specs, measure: TextLayout.measure), to: editor)
    }

    private func addCaptions(fromSubtitle mediaRef: String, editor: EditorViewModel) async throws -> ToolResult {
        guard let asset = editor.mediaAssets.first(where: { $0.id == mediaRef }) else {
            throw ToolError("add_captions: media asset not found: \(mediaRef)")
        }
        guard asset.type == .subtitle else {
            throw ToolError("add_captions: '\(mediaRef)' is \(asset.type.rawValue), not a subtitle file. Omit subtitleMediaRef to caption spoken audio.")
        }
        guard let url = editor.mediaResolver.resolveURL(for: asset.id) else {
            throw ToolError("add_captions: the subtitle file for '\(mediaRef)' is offline.")
        }
        let snapshot = timelineSnapshot(editor)
        do {
            let ids = try await editor.importCaptions(from: url)
            guard !ids.isEmpty else { throw ToolError("The subtitle file contains no captions.") }
            return mutationResult(editor, since: snapshot)
        } catch let error as SubtitleFileParser.ParseError {
            throw ToolError("add_captions: \(error.localizedDescription)")
        }
    }
}
