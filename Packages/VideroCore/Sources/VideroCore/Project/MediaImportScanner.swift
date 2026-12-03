import Foundation

/// Files and folders to import, as the media panel mirrors a dropped or picked folder tree.
public struct MediaImportPlan: Sendable {
    public enum Parent: Sendable, Equatable {
        case existingFolderId(String?)
        case plannedFolder(Int)
    }

    public struct Folder: Sendable, Equatable {
        public let name: String
        public let parent: Parent
    }

    public struct File: Sendable, Equatable {
        public let url: URL
        public let type: ClipType
        public let name: String
        public let parent: Parent
    }

    public var folders: [Folder] = []
    public var files: [File] = []
    public var rejectedUnsupportedNames: [String] = []
    public var rejectedLottieNames: [String] = []

    public init() {}

    /// The folder id a planned item lands in, once planned folders have ids.
    public static func folderId(for parent: Parent, plannedFolderIds: [String]) -> String? {
        switch parent {
        case .existingFolderId(let id): id
        case .plannedFolder(let index): plannedFolderIds[index]
        }
    }
}

/// Walks picked or dropped items: folders become media folders, files keep their name without the extension.
/// Call it off the main thread; it reads the file system.
public enum MediaImportScanner {
    public struct Root: Sendable {
        public let url: URL
        public let parentFolderId: String?

        public init(url: URL, parentFolderId: String?) {
            self.url = url
            self.parentFolderId = parentFolderId
        }
    }

    public static func scan(roots: [Root], isLottie: (URL) -> Bool) -> MediaImportPlan {
        var plan = MediaImportPlan()
        for root in roots {
            let parent = MediaImportPlan.Parent.existingFolderId(root.parentFolderId)
            if isDirectory(root.url) {
                scanFolder(at: root.url, parent: parent, isLottie: isLottie, into: &plan)
            } else {
                scanFile(at: root.url, parent: parent, isRootItem: true, isLottie: isLottie, into: &plan)
            }
        }
        return plan
    }

    public static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
    }

    private static func scan(entries: [URL], parent: MediaImportPlan.Parent, isLottie: (URL) -> Bool, into plan: inout MediaImportPlan) {
        let sorted = entries.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        for entry in sorted {
            if isDirectory(entry) {
                scanFolder(at: entry, parent: parent, isLottie: isLottie, into: &plan)
            } else {
                scanFile(at: entry, parent: parent, isRootItem: false, isLottie: isLottie, into: &plan)
            }
        }
    }

    private static func scanFolder(
        at url: URL, parent: MediaImportPlan.Parent, isLottie: (URL) -> Bool, into plan: inout MediaImportPlan
    ) {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) else { return }
        let folderIndex = plan.folders.count
        plan.folders.append(.init(name: url.lastPathComponent, parent: parent))
        scan(entries: entries, parent: .plannedFolder(folderIndex), isLottie: isLottie, into: &plan)
    }

    private static func scanFile(
        at url: URL, parent: MediaImportPlan.Parent, isRootItem: Bool, isLottie: (URL) -> Bool, into plan: inout MediaImportPlan
    ) {
        guard let type = ClipType(fileExtension: url.pathExtension.lowercased()) else {
            if isRootItem { plan.rejectedUnsupportedNames.append(url.lastPathComponent) }
            return
        }
        if type == .lottie, !isLottie(url) {
            plan.rejectedLottieNames.append(url.lastPathComponent)
            return
        }
        plan.files.append(.init(url: url, type: type, name: url.deletingPathExtension().lastPathComponent, parent: parent))
    }
}
