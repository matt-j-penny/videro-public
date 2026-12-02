import Foundation
import Observation

/// The user's editing profiles: one JSON file each in Application Support, shared by every project.
@Observable
@MainActor
final class EditingProfileStore {
    static let shared = EditingProfileStore()

    private(set) var profiles: [EditingProfile] = []
    /// The profile the AI agent follows when the user doesn't name one.
    var activeProfileID: String? {
        didSet { defaults.set(activeProfileID, forKey: Self.activeKey) }
    }

    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let defaults: UserDefaults
    private static let activeKey = EditingProfile.activeIDKey

    init(directory: URL? = nil, defaults: UserDefaults = .standard) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Videro/Profiles", isDirectory: true)
        self.defaults = defaults
        activeProfileID = defaults.string(forKey: Self.activeKey)
        reload()
    }

    var activeProfile: EditingProfile? {
        profiles.first { $0.id == activeProfileID }
    }

    func reload() {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        profiles = .decodeProfiles(files.filter { $0.pathExtension == "json" }.compactMap { try? Data(contentsOf: $0) })
        if activeProfile == nil { activeProfileID = profiles.first?.id }
    }

    /// Finds a profile by id, or by name ignoring case.
    func profile(matching reference: String) -> EditingProfile? {
        profiles.profile(matching: reference)
    }

    @discardableResult
    func add(_ profile: EditingProfile) throws -> EditingProfile {
        var profile = profile
        profile.name = profiles.uniqueName(profile.name, excluding: profile.id)
        try write(profile)
        profiles.append(profile)
        sortProfiles()
        if activeProfileID == nil { activeProfileID = profile.id }
        return profile
    }

    @discardableResult
    func duplicate(_ id: String) throws -> EditingProfile? {
        guard let copy = profiles.duplicate(id) else { return nil }
        return try add(copy)
    }

    func update(_ id: String, _ modify: (inout EditingProfile) -> Void) throws {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        var edited = profiles[index]
        modify(&edited)
        edited.id = id
        guard let profile = profiles.normalizedUpdate(edited) else { return }
        try write(profile)
        profiles[index] = profile
        sortProfiles()
    }

    typealias TemplateList = WritableKeyPath<EditingProfile, [EditingProfile.TemplateNote]>

    func addTemplate(_ template: MotionTemplate, to id: String, list: TemplateList = \.templates) throws {
        try update(id) { profile in
            guard !profile[keyPath: list].contains(where: { $0.templateID == template.id }) else { return }
            profile[keyPath: list].append(EditingProfile.TemplateNote(templateID: template.id, name: template.name))
        }
    }

    func removeTemplate(_ templateID: String, from id: String, list: TemplateList = \.templates) throws {
        try update(id) { $0[keyPath: list].removeAll { $0.templateID == templateID } }
    }

    var soundEffectsDirectory: URL {
        directory.appendingPathComponent(EditingProfile.soundEffectsDirectoryName, isDirectory: true)
    }

    func soundEffectURL(_ effect: EditingProfile.SoundEffect) -> URL {
        soundEffectsDirectory.appendingPathComponent(effect.fileName)
    }

    /// Copies the audio files into the sound effects folder and adds them to the profile.
    func importSoundEffects(from sources: [URL], to id: String) async throws {
        let effects = try await Self.copySoundEffects(sources, into: soundEffectsDirectory)
        guard profiles.contains(where: { $0.id == id }) else {
            discardSoundEffectFiles(effects.map(\.fileName))
            return
        }
        do {
            try update(id) { $0.soundEffects += effects }
        } catch {
            discardSoundEffectFiles(effects.map(\.fileName))
            throw error
        }
    }

    /// Keeps the file: projects import sound effects by reference, so deleting it would take their media offline.
    func removeSoundEffect(_ effectID: String, from id: String) throws {
        try update(id) { $0.soundEffects.removeAll { $0.id == effectID } }
    }

    func delete(_ id: String) throws {
        try? FileManager.default.removeItem(at: fileURL(for: id))
        profiles.removeAll { $0.id == id }
        if activeProfileID == id { activeProfileID = profiles.first?.id }
    }

    /// Best effort: the files were never added to a profile, so a failed delete only leaves an unused file.
    private func discardSoundEffectFiles(_ fileNames: [String]) {
        let urls = fileNames.map { soundEffectsDirectory.appendingPathComponent($0) }
        Task.detached(priority: .utility) {
            for url in urls { try? FileManager.default.removeItem(at: url) }
        }
    }

    @concurrent
    private nonisolated static func copySoundEffects(_ sources: [URL], into directory: URL) async throws -> [EditingProfile.SoundEffect] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var effects: [EditingProfile.SoundEffect] = []
        do {
            for source in sources {
                try Task.checkCancellation()
                let effect = EditingProfile.SoundEffect.copy(of: source.lastPathComponent)
                effects.append(effect)
                try FileManager.default.copyItem(at: source, to: directory.appendingPathComponent(effect.fileName))
            }
        } catch {
            for effect in effects { try? FileManager.default.removeItem(at: directory.appendingPathComponent(effect.fileName)) }
            throw error
        }
        return effects
    }

    private func sortProfiles() {
        profiles = profiles.sortedByName
    }

    private func fileURL(for id: String) -> URL {
        directory.appendingPathComponent(EditingProfile.fileName(id: id))
    }

    private func write(_ profile: EditingProfile) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try profile.encodedFile().write(to: fileURL(for: profile.id), options: .atomic)
    }
}
