import Foundation

private final class BundledResourceToken {}

enum BundledResource {
    static let bundle: Bundle = {
        guard Bundle.main.bundleURL.pathExtension != "app" else { return .main }
        let buildDirectory = Bundle(for: BundledResourceToken.self).bundleURL.deletingLastPathComponent()
        let resourceBundleURL = buildDirectory.appendingPathComponent("Videro_Videro.bundle")
        return Bundle(url: resourceBundleURL) ?? .main
    }()

    static func url(_ path: String) -> URL? {
        let buildDirectory = Bundle(for: BundledResourceToken.self).bundleURL.deletingLastPathComponent()
        let candidates = [
            Bundle.main.resourceURL?.appendingPathComponent(path),
            Bundle.main.resourceURL?.appendingPathComponent("Videro_Videro.bundle/\(path)"),
            buildDirectory.appendingPathComponent("Videro_Videro.bundle/\(path)"),
            // The Swift Build engine nests package resources like a regular bundle.
            Bundle.main.resourceURL?.appendingPathComponent("Videro_Videro.bundle/Contents/Resources/\(path)"),
            buildDirectory.appendingPathComponent("Videro_Videro.bundle/Contents/Resources/\(path)"),
        ].compactMap { $0 }
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }
}
