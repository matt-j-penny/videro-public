import Foundation
import Testing
@testable import Videro

struct MotionTemplateLibraryTests {
    @Test func everyBundledTemplateHasAPageAndThumbnail() async throws {
        let library = try await MotionTemplateLibrary.load()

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
}
