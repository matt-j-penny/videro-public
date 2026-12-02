import AppKit
import Foundation
import Observation

extension AppAppearance {
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

@MainActor @Observable
final class AppAppearanceStore {
    static let shared = AppAppearanceStore()

    var selection: AppAppearance {
        didSet {
            guard selection != oldValue else { return }
            defaults.set(selection.rawValue, forKey: AppAppearance.defaultsKey)
            apply()
        }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        selection = AppAppearance.stored(in: defaults)
    }

    func apply() {
        NSApp.appearance = selection.nsAppearance
    }
}
