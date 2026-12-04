import AVFoundation
import Foundation

/// HTML motion templates on the timeline: a template's page becomes a project media asset, and its
/// sound effects become audio clips linked to the template clip.
extension EditorViewModel {
    struct PlacedTemplate {
        let clipId: String
        let soundClipIds: [String]
    }

    enum TemplateEditError: LocalizedError {
        case notTemplate(String)
        case notPlaced

        var errorDescription: String? {
            switch self {
            case .notTemplate(let id): "Clip \(id) is not a template clip."
            case .notPlaced: "The template could not be placed on the timeline."
            }
        }
    }

    /// A sound effect's file in the project: an asset already there, or one to add.
    private struct ProjectSound {
        let sound: TemplatePage.Sound
        let asset: MediaAsset
        let isNew: Bool
    }

    /// Copies `template`'s page, or `edited` in its place, and its sounds into the project, then places it at
    /// `startFrame` (the playhead when nil) on the top video track with its sounds below. One undo step.
    @discardableResult
    func addTemplate(_ template: MotionTemplate, page edited: String? = nil, at startFrame: Int? = nil) async throws -> PlacedTemplate {
        let library = try await MotionTemplateCatalog.shared.load()
        let source: String
        if let edited { source = edited } else { source = try await TemplatePageFile.read(library.pageURL(for: template)) }
        let page = TemplatePage(html: TemplatePage.tagging(source, templateId: template.id))

        try projectPackageCoordinator.beginMutation()
        defer { projectPackageCoordinator.endMutation() }
        let sounds = try await projectSounds(for: page, root: library.root(for: template), pageURL: library.pageURL(for: template))
        let stagedPage = try await TemplateMediaFile.stage(page.html)
        let pageURL = try await commitStagedProjectMedia(
            stagedPage,
            filename: "template-\(UUID().uuidString.prefix(8)).html",
            workAlreadyAdmitted: true
        )
        let pageAsset = MediaAsset(url: pageURL, type: .template, name: template.name, duration: page.durationSeconds)
        pageAsset.sourceWidth = page.width
        pageAsset.sourceHeight = page.height
        pageAsset.sourceFPS = Double(page.fps)

        let start = max(0, startFrame ?? currentFrame)
        var placed = PlacedTemplate(clipId: "", soundClipIds: [])
        undo.perform("Add Template") {
            addToMediaLibrary(page: pageAsset, sounds: sounds.filter(\.isNew).map(\.asset), actionName: "Add Template")
            withTimelineSwap(actionName: "Add Template") {
                let duration = clipDurationFrames(for: pageAsset, segment: nil)
                let trackIndex = templateTrackIndex(startFrame: start, duration: duration)
                guard let clipId = placeClip(
                    asset: pageAsset, trackIndex: trackIndex, startFrame: start, durationFrames: duration, addLinkedAudio: false
                ).first else { return }
                let soundIds = timeline.placeTemplateSounds(sounds.map { soundMedia($0) }, forClipId: clipId)
                placed = PlacedTemplate(clipId: clipId, soundClipIds: soundIds)
            }
        }
        for sound in sounds { prepareMediaVisuals(for: sound.asset) }
        for asset in [pageAsset] + sounds.filter(\.isNew).map(\.asset) {
            await finalizeImportedAsset(asset)
        }
        guard !placed.clipId.isEmpty else { throw TemplateEditError.notPlaced }
        selectedClipIds = [placed.clipId]
        return placed
    }

    /// The page template clip `clipId` plays: its own edited page, or its asset's.
    func templatePage(ofClip clipId: String) async throws -> String {
        guard let clip = clipFor(id: clipId), clip.mediaType == .template, let asset = mediaAssetsById[clip.mediaRef] else {
            throw TemplateEditError.notTemplate(clipId)
        }
        if let page = clip.templatePage { return page }
        return try await TemplatePageFile.read(asset.url)
    }

    /// Gives template clip `clipId` its own page and places that page's sounds in place of the old ones, so it renders
    /// again. One undo step. Returns nil, changing nothing, when the page is the one the clip already plays.
    @discardableResult
    func setTemplatePage(clipId: String, page edited: String) async throws -> [String]? {
        let current = TemplatePage(html: try await templatePage(ofClip: clipId))
        let html = current.templateId.map { TemplatePage.tagging(edited, templateId: $0) } ?? edited
        guard html != current.html else { return nil }
        guard let fileURL = clipFor(id: clipId).flatMap({ mediaAssetsById[$0.mediaRef] })?.url else {
            throw TemplateEditError.notTemplate(clipId)
        }
        let page = TemplatePage(html: html)
        let location = try await TemplateVideoGenerator.location(of: page, fileURL: fileURL)

        try projectPackageCoordinator.beginMutation()
        defer { projectPackageCoordinator.endMutation() }
        let sounds = try await projectSounds(for: page, root: location.root, pageURL: location.page)
        guard clipFor(id: clipId)?.mediaType == .template else { throw TemplateEditError.notTemplate(clipId) }

        var soundIds: [String] = []
        undo.perform("Edit Template") {
            let added = sounds.filter(\.isNew).map(\.asset)
            if !added.isEmpty { addToMediaLibrary(page: nil, sounds: added, actionName: "Edit Template") }
            withTimelineSwap(actionName: "Edit Template") {
                timeline.modifyClip(id: clipId) { $0.templatePage = html }
                soundIds = timeline.placeTemplateSounds(sounds.map { soundMedia($0) }, forClipId: clipId)
            }
        }
        for sound in sounds { prepareMediaVisuals(for: sound.asset) }
        for asset in sounds.filter(\.isNew).map(\.asset) {
            await finalizeImportedAsset(asset)
        }
        return soundIds
    }

    /// The top video track when it is free over the range, or a new track above it.
    private func templateTrackIndex(startFrame: Int, duration: Int) -> Int {
        if let top = timeline.tracks.first, top.type == .video,
           !top.clips.contains(where: { $0.startFrame < startFrame + duration && $0.endFrame > startFrame }) {
            return 0
        }
        return insertTrack(at: 0, type: .video)
    }

    /// Adds a template page and new sound assets, the sounds in the Template Sounds folder, as part of the open undo step.
    private func addToMediaLibrary(page: MediaAsset?, sounds: [MediaAsset], actionName: String) {
        let before = mediaLibraryUndoSnapshot()
        undo.withoutRegistration {
            if !sounds.isEmpty {
                let name = L10n.string("Template Sounds")
                let folderId = mediaManifest.folders.first { $0.parentFolderId == nil && $0.name == name }?.id
                    ?? createFolder(name: name)
                for sound in sounds { sound.folderId = folderId }
            }
            let added: [MediaAsset] = (page.map { [$0] } ?? []) + sounds
            for asset in added { importMediaAsset(asset) }
        }
        undo.register(actionName, withTarget: self) { editor in
            editor.restoreMediaLibraryUndoSnapshot(before, actionName: actionName)
        }
    }

    private func soundMedia(_ sound: ProjectSound) -> TemplateSoundMedia {
        TemplateSoundMedia(media: MediaInfo(asset: sound.asset), sound: sound.sound)
    }

    /// Each of the page's sounds as a project asset, reusing one already in the Template Sounds folder.
    /// Sounds outside the template's folder, or on the web, are left out.
    // ponytail: a failure partway leaves the files already copied unreferenced in the package until it is cleaned.
    private func projectSounds(for page: TemplatePage, root: URL, pageURL: URL) async throws -> [ProjectSound] {
        let folderName = L10n.string("Template Sounds")
        let folderId = mediaManifest.folders.first { $0.parentFolderId == nil && $0.name == folderName }?.id
        let rootPath = root.standardizedFileURL.path + "/"
        var bySource: [String: (asset: MediaAsset, isNew: Bool)] = [:]
        var sounds: [ProjectSound] = []
        for sound in page.sounds {
            if let known = bySource[sound.source] {
                sounds.append(ProjectSound(sound: sound, asset: known.asset, isNew: false))
                continue
            }
            let file = pageURL.deletingLastPathComponent().appendingPathComponent(sound.source).standardizedFileURL
            guard file.isFileURL, file.path.hasPrefix(rootPath), URL(string: sound.source)?.scheme == nil else {
                Log.project.notice("template sound skipped source=\(sound.source)")
                continue
            }
            let name = file.deletingPathExtension().lastPathComponent
            if let folderId, let existing = mediaAssets.first(where: {
                $0.type == .audio && $0.folderId == folderId && $0.name == name && !isMediaOffline($0.id)
            }) {
                bySource[sound.source] = (existing, false)
                sounds.append(ProjectSound(sound: sound, asset: existing, isNew: false))
                continue
            }
            let staged = try await TemplateMediaFile.stageSound(file)
            let installed = try await commitStagedProjectMedia(
                staged.url,
                filename: "template-sound-\(UUID().uuidString.prefix(8)).\(file.pathExtension)",
                workAlreadyAdmitted: true
            )
            let asset = MediaAsset(url: installed, type: .audio, name: name, duration: staged.seconds)
            bySource[sound.source] = (asset, true)
            sounds.append(ProjectSound(sound: sound, asset: asset, isNew: true))
        }
        return sounds
    }
}

/// Staging for template pages and sounds on their way into a project, off the main actor.
enum TemplateMediaFile {
    @concurrent
    static func stage(_ html: String) async throws -> URL {
        try FileIO.stageData(Data(html.utf8), pathExtension: "html")
    }

    /// A staged copy of a sound file, and how long it plays.
    @concurrent
    static func stageSound(_ source: URL) async throws -> (url: URL, seconds: Double) {
        let staged = try FileIO.stageData(Data(contentsOf: source), pathExtension: source.pathExtension)
        let duration = try await AVURLAsset(url: staged).load(.duration).seconds
        return (staged, duration.isFinite ? duration : 0)
    }
}
