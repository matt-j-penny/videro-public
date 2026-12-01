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
    private static let activeKey = "editingProfiles.activeID"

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
        profiles = files
            .filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(EditingProfile.self, from: Data(contentsOf: $0)) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if activeProfile == nil { activeProfileID = profiles.first?.id }
    }

    /// Finds a profile by id, or by name ignoring case.
    func profile(matching reference: String) -> EditingProfile? {
        profiles.first { $0.id == reference }
            ?? profiles.first { $0.name.caseInsensitiveCompare(reference) == .orderedSame }
    }

    @discardableResult
    func add(_ profile: EditingProfile) throws -> EditingProfile {
        var profile = profile
        profile.name = uniqueName(profile.name, excluding: profile.id)
        try write(profile)
        profiles.append(profile)
        sortProfiles()
        if activeProfileID == nil { activeProfileID = profile.id }
        return profile
    }

    @discardableResult
    func duplicate(_ id: String) throws -> EditingProfile? {
        guard var copy = profiles.first(where: { $0.id == id }) else { return nil }
        copy.id = UUID().uuidString
        copy.name += " Copy"
        return try add(copy)
    }

    func update(_ id: String, _ modify: (inout EditingProfile) -> Void) throws {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        var profile = profiles[index]
        modify(&profile)
        profile.id = id
        profile.name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if profile.name.isEmpty { profile.name = profiles[index].name }
        guard profile != profiles[index] else { return }
        try write(profile)
        profiles[index] = profile
        sortProfiles()
    }

    func addTemplate(_ template: MotionTemplate, to id: String) throws {
        try update(id) { profile in
            guard !profile.templates.contains(where: { $0.templateID == template.id }) else { return }
            profile.templates.append(EditingProfile.TemplateNote(templateID: template.id, name: template.name))
        }
    }

    func removeTemplate(_ templateID: String, from id: String) throws {
        try update(id) { $0.templates.removeAll { $0.templateID == templateID } }
    }

    func delete(_ id: String) throws {
        try? FileManager.default.removeItem(at: fileURL(for: id))
        profiles.removeAll { $0.id == id }
        if activeProfileID == id { activeProfileID = profiles.first?.id }
    }

    private func sortProfiles() {
        profiles.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func uniqueName(_ name: String, excluding id: String) -> String {
        let taken = Set(profiles.filter { $0.id != id }.map { $0.name.lowercased() })
        guard taken.contains(name.lowercased()) else { return name }
        var suffix = 2
        while taken.contains("\(name) \(suffix)".lowercased()) { suffix += 1 }
        return "\(name) \(suffix)"
    }

    private func fileURL(for id: String) -> URL {
        directory.appendingPathComponent("\(id).json")
    }

    private func write(_ profile: EditingProfile) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(profile).write(to: fileURL(for: profile.id), options: .atomic)
    }
}
