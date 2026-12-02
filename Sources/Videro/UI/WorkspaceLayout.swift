import Foundation
import Observation

extension LayoutPreset {
    var shortcutLabel: String { "⌘\(shortcutKey)" }
}

@MainActor @Observable
final class WorkspaceLayoutStore {
    static let shared = WorkspaceLayoutStore()

    var selection: LayoutPreset {
        didSet {
            guard selection != oldValue else { return }
            defaults.set(selection.rawValue, forKey: LayoutPreset.defaultsKey)
        }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        selection = LayoutPreset.stored(in: defaults)
    }
}
