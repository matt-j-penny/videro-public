import Foundation

extension ProjectEntry {
    var isAccessible: Bool { FileManager.default.fileExists(atPath: url.path) }
}

struct ProjectDeletionResult: Sendable {
    let deletedIDs: Set<UUID>
    let failedNames: [String]
}

@Observable
@MainActor
final class ProjectRegistry {
    static let shared = ProjectRegistry()

    private(set) var entries: [ProjectEntry] = []

    var sortedEntries: [ProjectEntry] { entries.sortedByLastOpened }

    func id(for url: URL) -> UUID? { entries.id(for: url) }

    private let fileURL: URL
    private let disk = ProjectRegistryDisk()
    private var isLoading = false
    private var pendingMutations: [(inout [ProjectEntry]) -> Void] = []

    private init() {
        fileURL = Project.storageDirectory.appendingPathComponent(Project.registryFilename)
        load()
    }

    init(fileURL: URL) {
        self.fileURL = fileURL
        entries = Self.loadEntries(from: fileURL)
    }

    // MARK: - Mutations

    func register(_ url: URL) {
        mutate { $0.register(url) }
    }

    func remove(_ url: URL) {
        mutate { $0.remove(url) }
    }

    func delete(_ entries: [ProjectEntry]) async -> ProjectDeletionResult {
        let results = await disk.trash(entries)
        let deletedIDs = Set(results.compactMap { $0.deleted ? $0.id : nil })
        if !deletedIDs.isEmpty {
            mutate { current in current.removeAll { deletedIDs.contains($0.id) } }
        }
        return ProjectDeletionResult(
            deletedIDs: deletedIDs,
            failedNames: results.compactMap { $0.deleted ? nil : $0.name }
        )
    }

    func updateURL(from oldURL: URL, to newURL: URL) {
        mutate { $0.updateURL(from: oldURL, to: newURL) }
    }

    // MARK: - Persistence

    private func load() {
        isLoading = true
        Task { [weak self] in
            guard let self else { return }
            let loaded = await self.disk.load(from: self.fileURL)
            self.finishLoading(loaded)
        }
    }

    private func save() {
        Self.saveEntries(entries, to: fileURL)
    }

    private func mutate(_ apply: @escaping (inout [ProjectEntry]) -> Void) {
        guard !isLoading else {
            pendingMutations.append(apply)
            return
        }
        apply(&entries)
        save()
    }

    private func finishLoading(_ loaded: [ProjectEntry]) {
        entries = loaded
        isLoading = false
        guard !pendingMutations.isEmpty else { return }

        let mutations = pendingMutations
        pendingMutations.removeAll()
        for mutation in mutations {
            mutation(&entries)
        }
        save()
    }

    fileprivate nonisolated static func loadEntries(from fileURL: URL) -> [ProjectEntry] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        return .decodeRegistry(data)
    }

    fileprivate nonisolated static func saveEntries(_ entries: [ProjectEntry], to fileURL: URL) {
        guard let data = try? entries.encodedRegistry() else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

private actor ProjectRegistryDisk {
    struct TrashResult: Sendable {
        let id: UUID
        let name: String
        let deleted: Bool
    }

    func load(from fileURL: URL) -> [ProjectEntry] {
        Project.ensureStorageDirectory()
        return ProjectRegistry.loadEntries(from: fileURL)
    }

    func trashIfPresent(_ url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return true }
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            return true
        } catch {
            return false
        }
    }

    func trash(_ entries: [ProjectEntry]) -> [TrashResult] {
        entries.map {
            TrashResult(id: $0.id, name: $0.name, deleted: trashIfPresent($0.url))
        }
    }
}
