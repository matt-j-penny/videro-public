import AppKit
import AVFoundation

/// Where a take's files live until they are in a project, and how takes that never got there are found again.
enum RecordingTakeStore {
    struct Info: Codable, Equatable, Sendable {
        var name: String
        var projectPath: String
        var processID: Int32
    }

    struct UnfinishedTake: Sendable {
        let directory: URL
        let info: Info
        let media: [RecordedMedia]
    }

    static let infoFilename = "take.json"

    nonisolated static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Videro/Recording Takes", isDirectory: true)
    }

    nonisolated static var rescueRoot: URL {
        FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Videro Recordings", isDirectory: true)
    }

    nonisolated static func newTakeDirectory(in root: URL = root) -> URL {
        root.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    @concurrent static func create(at directory: URL, info: Info) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(info).write(to: directory.appendingPathComponent(infoFilename), options: .atomic)
    }

    @concurrent static func remove(_ directory: URL) async {
        try? FileManager.default.removeItem(at: directory)
    }

    /// The take's files that can still be opened, whether or not their writers finished.
    @concurrent static func readableMedia(in files: ScreenRecordingFiles) async -> [RecordedMedia] {
        var media: [RecordedMedia] = []
        for (url, kind) in [
            (files.screen, RecordedMedia.Kind.screen),
            (files.camera, .camera),
            (files.microphone, .microphone),
            (files.systemAudio, .systemAudio),
        ] where await isReadableMedia(at: url) {
            media.append(RecordedMedia(url: url, kind: kind))
        }
        return media
    }

    /// The take's recorded files still on disk, such as one installed nowhere because its writer failed.
    @concurrent static func remainingMedia(in files: ScreenRecordingFiles) async -> [URL] {
        [files.screen, files.camera, files.microphone, files.systemAudio]
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Files are written in fragments, so one cut off by a failure or a crash still opens up to its last fragment.
    @concurrent static func isReadableMedia(at url: URL) async -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        guard let duration = try? await AVURLAsset(url: url).load(.duration) else { return false }
        return duration.isValid && duration.seconds > 0
    }

    /// Takes recorded for `projectURL` whose recording process is gone. Takes with nothing readable are deleted.
    @concurrent static func unfinishedTakes(
        forProjectAt projectURL: URL,
        excluding activeDirectories: Set<URL>,
        in root: URL = root
    ) async -> [UnfinishedTake] {
        let projectPath = projectURL.standardizedFileURL.path
        let active = Set(activeDirectories.map(\.standardizedFileURL))
        let directories = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
        )) ?? []
        var takes: [UnfinishedTake] = []
        for directory in directories where !active.contains(directory.standardizedFileURL) {
            guard let data = try? Data(contentsOf: directory.appendingPathComponent(infoFilename)),
                  let info = try? JSONDecoder().decode(Info.self, from: data),
                  info.projectPath == projectPath, !isRecordingProcessAlive(info.processID) else { continue }
            let media = await readableMedia(in: ScreenRecordingFiles(directory: directory))
            if media.isEmpty {
                try? FileManager.default.removeItem(at: directory)
            } else {
                takes.append(UnfinishedTake(directory: directory, info: info, media: media))
            }
        }
        return takes
    }

    /// Moves a take that couldn't go into its project to the Movies folder, and returns where it went.
    @concurrent static func rescue(_ directory: URL, named name: String, to rescueRoot: URL = rescueRoot) async throws -> URL {
        try FileManager.default.createDirectory(at: rescueRoot, withIntermediateDirectories: true)
        let safeName = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".")
        var destination = rescueRoot.appendingPathComponent(safeName, isDirectory: true)
        if FileManager.default.fileExists(atPath: destination.path) {
            destination = rescueRoot.appendingPathComponent("\(safeName) \(UUID().uuidString.prefix(8))", isDirectory: true)
        }
        try FileManager.default.moveItem(at: directory, to: destination)
        try? FileManager.default.removeItem(at: destination.appendingPathComponent(infoFilename))
        return destination
    }

    /// A take belongs to a live recording only while a Videro process with its id is still running.
    private nonisolated static func isRecordingProcessAlive(_ processID: Int32) -> Bool {
        guard processID != getpid() else { return false }
        guard kill(processID, 0) == 0 else { return false }
        guard let bundleIdentifier = Bundle.main.bundleIdentifier else { return true }
        return NSRunningApplication(processIdentifier: processID)?.bundleIdentifier == bundleIdentifier
    }
}
