import Foundation
import VideroCore

/// `videro-engine home`: one request line in, one reply line out, for the home screen and Settings.
/// It runs apart from the open project's engine so registry, profile and skill work never waits on an edit.
public struct HomeRequest: Decodable, Sendable {
    public var command: String
    public var registryPath: String?
    public var path: String?
    public var paths: [String]?
    public var destination: String?
    public var slug: String?
    public var body: String?
    public var profilesDirectory: String?
    public var profile: EditingProfile?
    public var profileId: String?
    public var skillsDirectory: String?
    public var bundledSkillsDirectory: String?
    public var skill: SkillDraft?
    public var skillId: String?
    public var language: String?
    public var censorProfanity: Bool?
    public var status: Int?
    public var statusText: String?
    public var offsetSeconds: Double?
    public var outPath: String?
}

public struct SkillDraft: Codable, Sendable {
    public var id: String?
    public var name: String
    public var description: String
    public var instructions: String
}

public struct HomeReply: Encodable, Sendable {
    public var ok = true
    public var error: String?
    public var message: String?
    public var catalog: HomeCatalog?
    public var projects: [ProjectCard]?
    public var package: SamplePackageReply?
    public var profiles: [EditingProfile]?
    public var profile: EditingProfile?
    public var skills: [SkillCard]?
    public var skillId: String?
    public var deepgram: DeepgramRequestReply?

    static func failure(_ code: String, _ message: String) -> HomeReply {
        var reply = HomeReply()
        reply.ok = false
        reply.error = code
        reply.message = message
        return reply
    }
}

public struct ProjectCard: Encodable, Sendable {
    public var id: String
    public var name: String
    public var path: String
    public var createdMs: Double
    public var lastOpenedMs: Double
    public var accessible: Bool
    public var thumbnailPath: String?
}

public struct SamplePackageReply: Encodable, Sendable {
    public struct File: Encodable, Sendable {
        public var url: String
        public var path: String
    }

    public var packagePath: String
    /// The sample's own folder in the cache, removed whole when a download fails.
    public var folder: String
    public var poster: File?
    public var downloads: [File]
}

public struct SkillCard: Encodable, Sendable {
    public var id: String
    public var name: String
    public var description: String
    public var instructions: String
    public var path: String
    public var builtIn: Bool
    public var community: String?
}

public struct DeepgramRequestReply: Encodable, Sendable {
    public var listenURL: String
    public var verifyURL: String
    public var authorizationPrefix: String
    public var contentType: String
    public var timeoutSeconds: Double
}

public struct HomeCatalog: Encodable, Sendable {
    public struct Option: Encodable, Sendable {
        public var id: String
        public var label: String
    }
    public struct Aspect: Encodable, Sendable {
        public var label: String
        public var width: Int
        public var height: Int
    }
    public struct Quality: Encodable, Sendable {
        public var label: String
        public var shortEdge: Int
    }
    public struct Step: Encodable, Sendable {
        public var label: String
        public var summary: String
    }
    public struct Layout: Encodable, Sendable {
        public var id: String
        public var label: String
        public var shortcutKey: String
    }
    public struct ClipColor: Encodable, Sendable {
        public var id: String
        public var label: String
        public var defaultHex: String
        public var key: String
    }
    public struct VoiceMarkers: Encodable, Sendable {
        public var microphoneKey: String
        public var colorKey: String
        public var resumesPlaybackKey: String
        public var keepsEditorOpenKey: String
        public var holdDelayKey: String
        public var defaultColorHex: String
        public var defaultResumesPlayback: Bool
        public var defaultKeepsEditorOpen: Bool
        public var holdDelayOptions: [Double]
        public var defaultHoldDelaySeconds: Double
    }

    public var aspectPresets: [Aspect]
    public var frameRates: [Int]
    public var qualityPresets: [Quality]
    public var onboardingSteps: [Step]
    public var onboardingCompletedKey: String
    public var appearances: [Option]
    public var appearanceKey: String
    public var defaultAppearance: String
    public var layouts: [Layout]
    public var layoutKey: String
    public var clipColors: [ClipColor]
    public var voiceMarkers: VoiceMarkers
    public var activeProfileKey: String
    public var registryFilename: String
    public var thumbnailFilename: String
    public var skillLimits: [String: Int]
    public var cutHandleRange: [Int]
    public var minimumPauseRange: [Double]

    static let current = HomeCatalog(
        aspectPresets: AspectPreset.allCases.map { Aspect(label: $0.label, width: $0.width, height: $0.height) },
        frameRates: TimelineSettings.frameRatePresets,
        qualityPresets: QualityPreset.allCases.map { Quality(label: $0.label, shortEdge: $0.shortEdge) },
        onboardingSteps: OnboardingStep.allCases.map { Step(label: $0.label, summary: $0.summary) },
        onboardingCompletedKey: OnboardingStep.completedKey,
        appearances: AppAppearance.allCases.map { Option(id: $0.rawValue, label: $0.label) },
        appearanceKey: AppAppearance.defaultsKey,
        defaultAppearance: AppAppearance.defaultValue.rawValue,
        layouts: LayoutPreset.allCases.map { Layout(id: $0.rawValue, label: $0.label, shortcutKey: String($0.shortcutKey)) },
        layoutKey: LayoutPreset.defaultsKey,
        clipColors: TimelineClipColor.allCases.map {
            ClipColor(id: $0.rawValue, label: $0.label, defaultHex: $0.defaultHex, key: $0.defaultsKey)
        },
        voiceMarkers: VoiceMarkers(
            microphoneKey: VoiceMarkerSettings.Key.microphoneID,
            colorKey: VoiceMarkerSettings.Key.colorHex,
            resumesPlaybackKey: VoiceMarkerSettings.Key.resumesPlayback,
            keepsEditorOpenKey: VoiceMarkerSettings.Key.keepsEditorOpen,
            holdDelayKey: VoiceMarkerSettings.Key.holdDelaySeconds,
            defaultColorHex: VoiceMarkerSettings.defaultColorHex,
            defaultResumesPlayback: VoiceMarkerSettings.defaultResumesPlayback,
            defaultKeepsEditorOpen: VoiceMarkerSettings.defaultKeepsEditorOpen,
            holdDelayOptions: VoiceMarkerSettings.holdDelayOptions,
            defaultHoldDelaySeconds: VoiceMarkerSettings.defaultHoldDelaySeconds
        ),
        activeProfileKey: EditingProfile.activeIDKey,
        registryFilename: ProjectEntry.registryFilename,
        thumbnailFilename: ProjectEntry.thumbnailFilename,
        skillLimits: [
            "name": Skill.Limits.maximumNameLength,
            "description": Skill.Limits.maximumDescriptionLength,
            "instructions": Skill.Limits.maximumInstructionsLength,
        ],
        cutHandleRange: [CutHandles.range.lowerBound, CutHandles.range.upperBound],
        minimumPauseRange: [SilenceRemovalSettings.minimumPauseRange.lowerBound, SilenceRemovalSettings.minimumPauseRange.upperBound]
    )
}

private struct HomeFailure: Error {
    let code: String
    let message: String
}

public enum Home {
    public static func handle(line: String) -> HomeReply {
        guard let request = try? JSONDecoder().decode(HomeRequest.self, from: Data(line.utf8)) else {
            return .failure("invalid_request", "The request is not valid JSON for the home protocol")
        }
        do {
            return try handle(request)
        } catch let failure as HomeFailure {
            return .failure(failure.code, failure.message)
        } catch let error as DeepgramError {
            return .failure("deepgram_failed", error.localizedDescription)
        } catch {
            return .failure("failed", error.localizedDescription)
        }
    }

    static func handle(_ request: HomeRequest) throws -> HomeReply {
        var reply = HomeReply()
        switch request.command {
        case "catalog":
            reply.catalog = .current
        case "projects":
            reply.projects = projectCards(try readRegistry(request))
        case "registerProject":
            let path = try required(request.path, "path")
            var entries = try readRegistry(request)
            entries.register(URL(fileURLWithPath: path))
            try writeRegistry(entries, request)
            reply.projects = projectCards(entries)
        case "removeProjects":
            let paths = try required(request.paths, "paths")
            var entries = try readRegistry(request)
            for path in paths { entries.remove(URL(fileURLWithPath: path)) }
            try writeRegistry(entries, request)
            reply.projects = projectCards(entries)
        case "cachedSample":
            let folder = try sampleFolder(request)
            let contents = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            if let package = contents.first(where: { $0.pathExtension == ProjectPackage.fileExtension }) {
                reply.package = SamplePackageReply(
                    packagePath: folder.appendingPathComponent(package.lastPathComponent).path, folder: folder.path, poster: nil, downloads: []
                )
            }
        case "samplePackage":
            reply.package = try writeSamplePackage(body: try required(request.body, "body"), folder: try sampleFolder(request))
        case "profiles":
            reply.profiles = try readProfiles(request)
        case "saveProfile":
            reply = try saveProfile(request)
        case "duplicateProfile":
            let profiles = try readProfiles(request)
            guard let copy = profiles.duplicate(try required(request.profileId, "profileId")) else {
                throw HomeFailure(code: "profile_not_found", message: "No such profile")
            }
            try writeProfile(copy, request)
            reply.profile = copy
            reply.profiles = (profiles + [copy]).sortedByName
        case "deleteProfile":
            let id = try required(request.profileId, "profileId")
            guard try readProfiles(request).contains(where: { $0.id == id }) else {
                throw HomeFailure(code: "profile_not_found", message: "No such profile")
            }
            try FileManager.default.removeItem(at: profilesDirectory(request).appendingPathComponent(EditingProfile.fileName(id: id)))
            reply.profiles = try readProfiles(request)
        case "importSoundEffects":
            reply = try importSoundEffects(request)
        case "skills":
            reply.skills = skills(request)
        case "saveSkill":
            reply.skillId = try saveSkill(request)
            reply.skills = skills(request)
        case "deleteSkill":
            let id = try required(request.skillId, "skillId")
            guard Skill.isValidID(id) else { throw HomeFailure(code: "invalid_request", message: "Invalid skill id") }
            let folder = try skillsDirectory(request).appendingPathComponent(id, isDirectory: true)
            guard FileManager.default.fileExists(atPath: folder.appendingPathComponent("SKILL.md").path) else {
                throw HomeFailure(code: "skill_not_found", message: "No such skill")
            }
            try FileManager.default.removeItem(at: folder)
            reply.skills = skills(request)
        case "deepgramRequest":
            reply.deepgram = DeepgramRequestReply(
                listenURL: Deepgram.listenURL(language: request.language, censorProfanity: request.censorProfanity ?? false).absoluteString,
                verifyURL: Deepgram.verifyURL.absoluteString,
                authorizationPrefix: Deepgram.authorization(apiKey: ""),
                contentType: Deepgram.audioContentType,
                timeoutSeconds: Deepgram.requestTimeoutSeconds
            )
        case "deepgramCheck":
            try checkDeepgram(request)
        case "deepgramTranscript":
            try checkDeepgram(request)
            let result = try Deepgram.decode(Data(try required(request.body, "body").utf8), requestedLanguage: request.language)
                .offsetting(by: request.offsetSeconds ?? 0)
            let out = URL(fileURLWithPath: try required(request.outPath, "outPath"))
            try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(result).write(to: out, options: .atomic)
        default:
            throw HomeFailure(code: "unknown_command", message: "Unknown command \(request.command)")
        }
        return reply
    }

    private static func required<T>(_ value: T?, _ name: String) throws -> T {
        guard let value else { throw HomeFailure(code: "invalid_request", message: "Missing \(name)") }
        return value
    }

    // MARK: Projects

    private static func readRegistry(_ request: HomeRequest) throws -> [ProjectEntry] {
        let url = URL(fileURLWithPath: try required(request.registryPath, "registryPath"))
        guard let data = FileManager.default.contents(atPath: url.path) else { return [] }
        return .decodeRegistry(data)
    }

    private static func writeRegistry(_ entries: [ProjectEntry], _ request: HomeRequest) throws {
        let url = URL(fileURLWithPath: try required(request.registryPath, "registryPath"))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try entries.encodedRegistry().write(to: url, options: .atomic)
    }

    private static func projectCards(_ entries: [ProjectEntry]) -> [ProjectCard] {
        entries.sortedByLastOpened.map { entry in
            let path = entry.url.path
            let thumbnail = entry.url.appendingPathComponent(ProjectEntry.thumbnailFilename).path
            var isDirectory: ObjCBool = false
            let accessible = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
            return ProjectCard(
                id: entry.id.uuidString,
                name: entry.name,
                path: path,
                createdMs: entry.createdDate.timeIntervalSince1970 * 1000,
                lastOpenedMs: entry.lastOpenedDate.timeIntervalSince1970 * 1000,
                accessible: accessible,
                thumbnailPath: accessible && FileManager.default.fileExists(atPath: thumbnail) ? thumbnail : nil
            )
        }
    }

    // MARK: Samples

    /// The sample's folder in the samples cache, as the Mac names it.
    private static func sampleFolder(_ request: HomeRequest) throws -> URL {
        URL(fileURLWithPath: try required(request.destination, "destination"), isDirectory: true)
            .appendingPathComponent(SampleProjectPackage.safeName(try required(request.slug, "slug")), isDirectory: true)
    }

    /// Replaces any partial copy with `folder/<title>.videro` holding the sample's documents, and names every file to download into it.
    private static func writeSamplePackage(body: String, folder: URL) throws -> SamplePackageReply {
        let package = try SampleProjectPackage.parse(Data(body.utf8))
        try? FileManager.default.removeItem(at: folder)
        let root = folder.appendingPathComponent(package.packageName, isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(ProjectPackage.mediaDirectoryName, isDirectory: true),
            withIntermediateDirectories: true
        )
        try package.projectData.write(to: root.appendingPathComponent(ProjectPackage.timelineFilename), options: .atomic)
        try package.manifestData.write(to: root.appendingPathComponent(ProjectPackage.manifestFilename), options: .atomic)
        return SamplePackageReply(
            packagePath: root.path,
            folder: folder.path,
            poster: package.posterURL.map {
                .init(url: $0.absoluteString, path: root.appendingPathComponent(ProjectEntry.thumbnailFilename).path)
            },
            downloads: package.downloads.map {
                .init(url: $0.url.absoluteString, path: root.appendingPathComponent($0.relativePath).path)
            }
        )
    }

    // MARK: Profiles

    private static func profilesDirectory(_ request: HomeRequest) throws -> URL {
        URL(fileURLWithPath: try required(request.profilesDirectory, "profilesDirectory"), isDirectory: true)
    }

    private static func readProfiles(_ request: HomeRequest) throws -> [EditingProfile] {
        let directory = try profilesDirectory(request)
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return .decodeProfiles(files.filter { $0.pathExtension == "json" }.compactMap { FileManager.default.contents(atPath: $0.path) })
    }

    private static func writeProfile(_ profile: EditingProfile, _ request: HomeRequest) throws {
        let directory = try profilesDirectory(request)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try profile.encodedFile().write(to: directory.appendingPathComponent(EditingProfile.fileName(id: profile.id)), options: .atomic)
    }

    /// A profile with a new id is added under a unique name; an existing one is updated when it changed.
    private static func saveProfile(_ request: HomeRequest) throws -> HomeReply {
        var profile = try required(request.profile, "profile")
        var profiles = try readProfiles(request)
        var reply = HomeReply()
        if profiles.contains(where: { $0.id == profile.id }) {
            if let updated = profiles.normalizedUpdate(profile) {
                try writeProfile(updated, request)
                profiles.removeAll { $0.id == updated.id }
                profiles.append(updated)
            }
            reply.profile = profiles.first { $0.id == profile.id }
        } else {
            profile.name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !profile.name.isEmpty else { throw HomeFailure(code: "invalid_request", message: "A profile needs a name") }
            profile.name = profiles.uniqueName(profile.name, excluding: profile.id)
            try writeProfile(profile, request)
            profiles.append(profile)
            reply.profile = profile
        }
        reply.profiles = profiles.sortedByName
        return reply
    }

    /// Copies the files into the sound effects folder beside the profiles and adds them to the profile.
    private static func importSoundEffects(_ request: HomeRequest) throws -> HomeReply {
        let id = try required(request.profileId, "profileId")
        let sources = try required(request.paths, "paths")
        let profiles = try readProfiles(request)
        guard var profile = profiles.first(where: { $0.id == id }) else {
            throw HomeFailure(code: "profile_not_found", message: "No such profile")
        }
        let folder = try profilesDirectory(request).appendingPathComponent(EditingProfile.soundEffectsDirectoryName, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var effects: [EditingProfile.SoundEffect] = []
        do {
            for source in sources {
                let effect = EditingProfile.SoundEffect.copy(of: URL(fileURLWithPath: source).lastPathComponent)
                try FileManager.default.copyItem(at: URL(fileURLWithPath: source), to: folder.appendingPathComponent(effect.fileName))
                effects.append(effect)
            }
            profile.soundEffects += effects
            try writeProfile(profile, request)
        } catch {
            for effect in effects { try? FileManager.default.removeItem(at: folder.appendingPathComponent(effect.fileName)) }
            throw error
        }
        var reply = HomeReply()
        reply.profile = profile
        reply.profiles = (profiles.filter { $0.id != id } + [profile]).sortedByName
        return reply
    }

    // MARK: Skills

    private static func skillsDirectory(_ request: HomeRequest) throws -> URL {
        URL(fileURLWithPath: try required(request.skillsDirectory, "skillsDirectory"), isDirectory: true)
    }

    /// The user's skills, then the bundled ones they haven't replaced, by name.
    private static func skills(_ request: HomeRequest) -> [SkillCard] {
        let user = request.skillsDirectory.map { SkillTools.scan([URL(fileURLWithPath: $0, isDirectory: true)]) } ?? []
        let userIDs = Set(user.map(\.skill.id))
        let bundled = (request.bundledSkillsDirectory.map { SkillTools.scan([URL(fileURLWithPath: $0, isDirectory: true)]) } ?? [])
            .filter { !userIDs.contains($0.skill.id) }
        let card = { (found: (skill: Skill, body: String, text: String), builtIn: Bool) in
            SkillCard(id: found.skill.id, name: found.skill.name, description: found.skill.description, instructions: found.body,
                      path: found.skill.path.path, builtIn: builtIn, community: found.skill.community)
        }
        return (user.map { card($0, false) } + bundled.map { card($0, true) })
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Creates a skill folder named from the skill's name, or rewrites an existing skill's fields.
    private static func saveSkill(_ request: HomeRequest) throws -> String {
        let draft = try required(request.skill, "skill")
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let description = draft.description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !description.isEmpty, !name.contains("\n"), !description.contains("\n") else {
            throw HomeFailure(code: "invalid_skill", message: "A skill needs a one-line name and description")
        }
        guard name.count <= Skill.Limits.maximumNameLength, description.count <= Skill.Limits.maximumDescriptionLength,
              draft.instructions.count <= Skill.Limits.maximumInstructionsLength else {
            throw HomeFailure(code: "invalid_skill", message: "The skill is too long")
        }
        let directory = try skillsDirectory(request)
        if let id = draft.id {
            guard Skill.isValidID(id) else { throw HomeFailure(code: "invalid_request", message: "Invalid skill id") }
            let file = directory.appendingPathComponent(id, isDirectory: true).appendingPathComponent("SKILL.md")
            guard let data = FileManager.default.contents(atPath: file.path), let raw = String(data: data, encoding: .utf8) else {
                throw HomeFailure(code: "skill_not_found", message: "No such skill")
            }
            let updated = SkillFrontmatter.replacingFields(raw, name: name, description: description, instructions: draft.instructions)
            if updated != raw { try Data(updated.utf8).write(to: file, options: .atomic) }
            return id
        }
        let base = Skill.suggestedID(for: name)
        var id = base
        var suffix = 2
        while FileManager.default.fileExists(atPath: directory.appendingPathComponent(id).path) {
            id = "\(base)-\(suffix)"
            suffix += 1
        }
        let folder = directory.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            let text = SkillFrontmatter.contents(name: name, description: description, instructions: draft.instructions)
            try Data(text.utf8).write(to: folder.appendingPathComponent("SKILL.md"), options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return id
    }

    // MARK: Deepgram

    private static func checkDeepgram(_ request: HomeRequest) throws {
        if let error = Deepgram.error(status: try required(request.status, "status"), body: Data((request.body ?? "").utf8),
                                      statusText: request.statusText ?? "") {
            throw HomeFailure(code: error == .rejectedKey ? "deepgram_rejected_key" : "deepgram_failed",
                              message: error.localizedDescription)
        }
    }
}
