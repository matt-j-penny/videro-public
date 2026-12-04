import Foundation

struct RecordedMedia: Sendable {
    enum Kind: String, Sendable {
        case screen, camera, microphone, systemAudio

        var clipType: ClipType {
            switch self {
            case .screen, .camera: .video
            case .microphone, .systemAudio: .audio
            }
        }
    }

    let url: URL
    let kind: Kind
    var clicks: [RecordedClick] = []
}

/// One media asset of an installed recording, and which part of the recording it holds.
struct RecordedAsset {
    let kind: RecordedMedia.Kind
    let asset: MediaAsset
}

extension EditorViewModel {
    enum RecordingInstallError: LocalizedError {
        case noProject
        case nothingRecorded

        var errorDescription: String? {
            switch self {
            case .noProject: "No project is open."
            case .nothingRecorded: "The recording produced no media."
            }
        }
    }

    /// Moves a finished recording's files into the project and adds them to their own folder inside Recordings as one undo step.
    @discardableResult
    func addRecordingToMedia(_ media: [RecordedMedia], name: String) async throws -> [RecordedAsset] {
        guard projectURL != nil else { throw RecordingInstallError.noProject }
        guard !media.isEmpty else { throw RecordingInstallError.nothingRecorded }
        try projectPackageCoordinator.beginMutation()
        defer { projectPackageCoordinator.endMutation() }

        let recordingID = UUID().uuidString.prefix(8)
        var recorded: [RecordedAsset] = []
        var failure: (any Error)?
        for item in media {
            do {
                let committedURL = try await commitStagedProjectMedia(
                    item.url,
                    filename: "recording-\(recordingID)-\(item.kind.rawValue).\(item.url.pathExtension)",
                    workAlreadyAdmitted: true,
                    keepsStagedFileOnFailure: true
                )
                let asset = MediaAsset(url: committedURL, type: item.kind.clipType, name: recordingAssetName(name, kind: item.kind))
                if !item.clicks.isEmpty { asset.clicks = item.clicks }
                recorded.append(RecordedAsset(kind: item.kind, asset: asset))
            } catch {
                failure = error
                break
            }
        }
        // A file that failed to install must not hide the ones that did.
        guard !recorded.isEmpty else { throw failure ?? RecordingInstallError.nothingRecorded }
        let assets = recorded.map(\.asset)

        undo.perform("Add Recording") {
            let before = mediaLibraryUndoSnapshot()
            undo.withoutRegistration {
                let folderId = createFolder(name: name, in: recordingsFolderId())
                for asset in assets {
                    asset.folderId = folderId
                    importMediaAsset(asset)
                }
            }
            undo.register("Add Recording", withTarget: self) { editor in
                editor.restoreMediaLibraryUndoSnapshot(before, actionName: "Add Recording")
            }
            onProjectCheckpointRequired?()
        }
        for asset in assets {
            await finalizeImportedAsset(asset)
        }
        if let failure { throw failure }
        return recorded
    }

    /// Stacks a recording at the playhead on new tracks: camera inset over the screen, audio below, all linked. One undo step.
    @discardableResult
    func addRecordingToTimeline(_ recording: [RecordedAsset]) -> [String] {
        let present = recording.filter { mediaAssetsById[$0.asset.id] === $0.asset }
        guard !present.isEmpty else { return [] }
        let startFrame = max(0, currentFrame)
        var clipIds: [String] = []
        withTimelineSwap(actionName: "Add Recording to Timeline") {
            var clipIdByKind: [RecordedMedia.Kind: String] = [:]
            // Each video track is inserted at the top, so the camera ends up above the screen.
            for kind in [RecordedMedia.Kind.screen, .camera, .microphone, .systemAudio] {
                guard let asset = present.first(where: { $0.kind == kind })?.asset else { continue }
                let trackIndex = insertTrack(
                    at: kind.clipType == .video ? 0 : timeline.tracks.count,
                    type: kind.clipType
                )
                let ids = placeClip(
                    asset: asset,
                    trackIndex: trackIndex,
                    startFrame: startFrame,
                    durationFrames: clipDurationFrames(for: asset, segment: nil),
                    addLinkedAudio: false
                )
                clipIdByKind[kind] = ids.first
                clipIds.append(contentsOf: ids)
            }
            if clipIdByKind[.screen] != nil, let cameraClipId = clipIdByKind[.camera],
               let inset = VideoLayout.pipBottomRight.slots.max(by: { $0.z < $1.z }) {
                applyLayoutPlacement(clipId: cameraClipId, in: inset.rect, fit: .fill)
            }
            linkClips(ids: Set(clipIds))
        }
        if !clipIds.isEmpty { selectedClipIds = Set(clipIds) }
        return clipIds
    }

    private func recordingAssetName(_ name: String, kind: RecordedMedia.Kind) -> String {
        switch kind {
        case .screen: name
        case .camera: L10n.string("\(name) – Camera")
        case .microphone: L10n.string("\(name) – Microphone")
        case .systemAudio: L10n.string("\(name) – System Audio")
        }
    }

    private func recordingsFolderId() -> String {
        let name = L10n.string("Recordings")
        if let existing = mediaManifest.folders.first(where: { $0.parentFolderId == nil && $0.name == name }) {
            return existing.id
        }
        return createFolder(name: name)
    }
}
