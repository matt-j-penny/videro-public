import AppKit

/// A version as its numeric parts, so "0.10.0" sorts above "0.9.1".
struct AppVersion: Comparable, Sendable {
    let parts: [Int]

    /// Accepts "1.2.3" or a release tag like "v1.2.3"; anything else is not a version.
    init?(_ text: String) {
        let trimmed = text.hasPrefix("v") ? String(text.dropFirst()) : text
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard !parts.isEmpty, parts.allSatisfy({ $0 != nil && $0! >= 0 }) else { return nil }
        self.parts = parts.map { $0! }
    }

    static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        let count = max(lhs.parts.count, rhs.parts.count)
        for index in 0..<count {
            let l = index < lhs.parts.count ? lhs.parts[index] : 0
            let r = index < rhs.parts.count ? rhs.parts[index] : 0
            if l != r { return l < r }
        }
        return false
    }

    static func == (lhs: AppVersion, rhs: AppVersion) -> Bool { !(lhs < rhs) && !(rhs < lhs) }

    var description: String { parts.map(String.init).joined(separator: ".") }
}

/// A published Videro release.
struct AppRelease: Equatable, Sendable {
    let version: AppVersion
    let pageURL: URL

    /// The newest published release in GitHub's release list; drafts and tags that aren't versions are skipped.
    static func newest(inGitHubReleases data: Data) -> AppRelease? {
        guard let entries = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        return entries.compactMap { entry -> AppRelease? in
            guard entry["draft"] as? Bool != true,
                  let tag = entry["tag_name"] as? String, let version = AppVersion(tag),
                  let page = (entry["html_url"] as? String).flatMap(URL.init(string:)) else { return nil }
            return AppRelease(version: version, pageURL: page)
        }.max { $0.version < $1.version }
    }
}

/// Tells the user when a newer Videro is published. It never installs anything: builds are not
/// signed with a Developer ID, so there is nothing an updater could verify a download against.
@MainActor @Observable
final class Updater: NSObject {
    static let shared = Updater()

    static let releasesPage = URL(string: "https://github.com/matt-j-penny/videro/releases")!
    private nonisolated static let releasesFeed = URL(string: "https://api.github.com/repos/matt-j-penny/videro/releases?per_page=30")!
    private static let recheckInterval: TimeInterval = 3600

    private(set) var updateAvailable = false
    private(set) var updateVersion: String?
    private var updatePage: URL?

    private let currentVersion: AppVersion?
    private var lastCheck: Date?
    private var checkTask: Task<AppRelease?, Never>?
    private var activeObserver: NSObjectProtocol?

    private override init() {
        // A development run has no meaningful version to compare.
        currentVersion = Bundle.main.bundleURL.pathExtension == "app"
            ? (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).flatMap(AppVersion.init)
            : nil
        super.init()
        guard currentVersion != nil else { return }
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIfStale() }
        }
        checkIfStale()
    }

    private func checkIfStale() {
        if let lastCheck, Date().timeIntervalSince(lastCheck) < Self.recheckInterval { return }
        Task { await refresh() }
    }

    /// Fetches the newest release and updates the badge. Concurrent callers share one request.
    @discardableResult
    private func refresh() async -> AppRelease? {
        if let checkTask { return await checkTask.value }
        let task = Task<AppRelease?, Never> { await Self.fetchNewestRelease() }
        checkTask = task
        let newest = await task.value
        checkTask = nil
        lastCheck = Date()
        // A failed check says nothing about what is published, so it leaves the badge as it was.
        guard let newest, let currentVersion else { return newest }
        updateAvailable = newest.version > currentVersion
        updateVersion = updateAvailable ? newest.version.description : nil
        updatePage = updateAvailable ? newest.pageURL : nil
        return newest
    }

    @concurrent
    private static func fetchNewestRelease() async -> AppRelease? {
        var request = URLRequest(url: releasesFeed)
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Videro", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                Log.app.warning("update check failed status=\((response as? HTTPURLResponse)?.statusCode ?? -1)")
                return nil
            }
            return AppRelease.newest(inGitHubReleases: data)
        } catch {
            Log.app.warning("update check failed error=\(error.localizedDescription)")
            return nil
        }
    }

    /// Opens the page for the newer version, where the user downloads it themselves.
    func openDownloadPage() {
        NSWorkspace.shared.open(updatePage ?? Self.releasesPage)
    }

    /// The menu command: checks now and always reports the outcome.
    @objc func checkForUpdates(_ sender: Any?) {
        Task {
            let newest = await refresh()
            let alert = NSAlert()
            if updateAvailable, let updateVersion {
                alert.messageText = L10n.string("Videro \(updateVersion) is available")
                alert.informativeText = L10n.string("Download it from the releases page and replace this copy of Videro.")
                alert.addButton(withTitle: L10n.string("Open Download Page"))
                alert.addButton(withTitle: L10n.string("Later"))
                if alert.runModal() == .alertFirstButtonReturn { openDownloadPage() }
            } else if newest == nil {
                alert.messageText = L10n.string("Couldn’t check for updates")
                alert.informativeText = L10n.string("Check your internet connection, or look at the releases page.")
                alert.addButton(withTitle: L10n.string("OK"))
                alert.addButton(withTitle: L10n.string("Open Releases Page"))
                if alert.runModal() == .alertSecondButtonReturn { NSWorkspace.shared.open(Self.releasesPage) }
            } else {
                alert.messageText = L10n.string("Videro is up to date")
                alert.addButton(withTitle: L10n.string("OK"))
                alert.runModal()
            }
        }
    }
}
