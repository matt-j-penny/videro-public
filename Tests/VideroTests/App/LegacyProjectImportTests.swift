import Foundation
import Testing
@testable import Videro

@Suite("Legacy project import")
struct LegacyProjectImportTests {
    @Test func vidiotProjectIsRenamedInPlace() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let legacy = folder.appendingPathComponent("Cut.vidiot")
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: legacy.appendingPathComponent(ProjectPackage.timelineFilename))
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Cut.videro"), withIntermediateDirectories: true)

        let imported = try AppState.importingProject(at: legacy)

        #expect(imported.lastPathComponent == "Cut 2.videro")
        #expect(!FileManager.default.fileExists(atPath: legacy.path))
        #expect(FileManager.default.fileExists(atPath: imported.appendingPathComponent(ProjectPackage.timelineFilename).path))
    }

    @Test func videroProjectIsUntouched() throws {
        let url = URL(fileURLWithPath: "/tmp/Cut.videro")
        #expect(try AppState.importingProject(at: url) == url)
    }
}
