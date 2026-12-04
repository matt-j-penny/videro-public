import Foundation
import Testing
@testable import Videro

struct MotionTemplateLibraryTests {
    private static func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("templates-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func everyBundledTemplateHasAPageAndThumbnail() async throws {
        let userRoot = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: userRoot) }
        let library = try await MotionTemplateLibrary.load(userStore: UserTemplateStore(root: userRoot))

        #expect(!library.templates.isEmpty)
        #expect(Set(library.templates.map(\.id)).count == library.templates.count)
        for template in library.templates {
            #expect(template.technical.width > 0 && template.technical.height > 0, "\(template.id)")
            #expect(FileManager.default.fileExists(atPath: library.pageURL(for: template).path), "\(template.id)")
            #expect(await MotionTemplateLibrary.thumbnail(at: library.thumbnailURL(for: template)) != nil, "\(template.id)")
        }
    }

    @Test func searchMatchesNameAndDescription() {
        let template = MotionTemplate(
            id: "lower-third",
            name: "Lower Third",
            path: "lower-third.html",
            description: "Animated title over a gradient.",
            technical: .init(width: 1920, height: 1080)
        )

        #expect(template.matches(""))
        #expect(template.matches("lower"))
        #expect(template.matches("GRADIENT"))
        #expect(!template.matches("karaoke"))
    }

    @Test func importsAFolderWithItsAssetsAndListsItFirst() async throws {
        let workspace = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let source = workspace.appendingPathComponent("Stat Card", isDirectory: true)
        try FileManager.default.createDirectory(at: source.appendingPathComponent("assets"), withIntermediateDirectories: true)
        try Data(#"<div data-width="1080" data-height="1920"></div>"#.utf8).write(to: source.appendingPathComponent("index.html"))
        try Data("sfx".utf8).write(to: source.appendingPathComponent("assets/pop.m4a"))
        let store = UserTemplateStore(root: workspace.appendingPathComponent("Library"))

        let (template, list) = try await store.importTemplate(from: source)
        let library = MotionTemplateLibrary(
            builtInRoot: workspace, userRoot: store.root, builtIn: [], user: list.templates
        )

        #expect(template.name == "Stat Card")
        #expect(template.technical == .init(width: 1080, height: 1920))
        #expect(library.isUserTemplate(template) && library.templates.first == template)
        #expect(FileManager.default.fileExists(atPath: library.pageURL(for: template).path))
        #expect(FileManager.default.fileExists(atPath: store.root.appendingPathComponent("\(template.id)/assets/pop.m4a").path))
        #expect(try await store.templates().templates == [template])
    }

    @Test func folderWithoutAnEntryPageIsRefusedAndLeavesNothingBehind() async throws {
        let workspace = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let source = workspace.appendingPathComponent("Pages", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data().write(to: source.appendingPathComponent("a.html"))
        try Data().write(to: source.appendingPathComponent("b.html"))
        let store = UserTemplateStore(root: workspace.appendingPathComponent("Library"))

        await #expect(throws: UserTemplateStore.ImportError.self) { try await store.importTemplate(from: source) }
        #expect(try await store.templates().templates.isEmpty)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: store.root.path))?.isEmpty ?? true)
    }

    @Test func removingATemplateDeletesOnlyVideroCopy() async throws {
        let workspace = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let source = workspace.appendingPathComponent("title.html")
        try Data("<div></div>".utf8).write(to: source)
        let store = UserTemplateStore(root: workspace.appendingPathComponent("Library"))
        let (template, imported) = try await store.importTemplate(from: source)

        let removed = try await store.remove(id: template.id)

        #expect(removed.templates.isEmpty && removed.revision > imported.revision)
        #expect(!FileManager.default.fileExists(atPath: store.root.appendingPathComponent(template.id).path))
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    @Test func savedTemplatesKeepTheirNameAndWhenToUseThem() async throws {
        let workspace = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let source = workspace.appendingPathComponent("index.html")
        try Data(#"<div data-width="1080" data-height="1920"></div>"#.utf8).write(to: source)
        let store = UserTemplateStore(root: workspace.appendingPathComponent("Library"))

        let (template, _) = try await store.importTemplate(from: source, name: "Stat Punch", description: "A number that should land hard")
        #expect(template.name == "Stat Punch" && template.description == "A number that should land hard")
        #expect(template.technical == .init(width: 1080, height: 1920))

        let updated = try await store.updateDetails(id: template.id, name: "Big Stat", description: "Any key number")
        #expect(updated.templates.map(\.name) == ["Big Stat"])
        #expect(try await store.templates().templates.first?.description == "Any key number")
        await #expect(throws: UserTemplateStore.ImportError.missing) {
            try await store.updateDetails(id: "user-gone", name: "x", description: "")
        }
    }
}
