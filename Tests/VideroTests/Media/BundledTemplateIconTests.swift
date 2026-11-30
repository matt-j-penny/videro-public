import Foundation
import Testing
@testable import Videro

@Suite("Bundled template icons")
struct BundledTemplateIconTests {
    @Test func everyTemplateIconReferenceResolvesInsideTheLibrary() async throws {
        let root = try #require(BundledResource.url("Templates"))
        let missing = try await Self.missingIconReferences(in: root)
        #expect(missing.isEmpty, "Missing icons: \(missing)")
    }

    @Test func solarIconPackShipsWithLicense() throws {
        let icons = try #require(BundledResource.url("Templates/assets/icons/solar"))
        #expect(FileManager.default.fileExists(atPath: icons.appendingPathComponent("LICENSE.txt").path))
        #expect(FileManager.default.fileExists(atPath: icons.appendingPathComponent("brain.svg").path))
    }

    @concurrent
    private static func missingIconReferences(in root: URL) async throws -> [String] {
        let pages = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "html" }
        let pattern = /src="([^"]*[Ii]cons\/[^"]+)"/
        return try pages.flatMap { page -> [String] in
            let html = try String(contentsOf: page, encoding: .utf8)
            return html.matches(of: pattern).compactMap { match in
                let path = String(match.1)
                let target = root.appendingPathComponent(path.removingPercentEncoding ?? path).standardized
                let inside = target.path.hasPrefix(root.standardized.path + "/")
                return inside && FileManager.default.fileExists(atPath: target.path)
                    ? nil : "\(page.lastPathComponent): \(path)"
            }
        }
    }
}
