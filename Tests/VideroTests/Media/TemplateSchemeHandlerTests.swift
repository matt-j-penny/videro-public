import Foundation
import Testing
@testable import Videro

@Suite("Template scheme handler")
@MainActor
struct TemplateSchemeHandlerTests {
    @Test(arguments: [
        ("bytes=0-99", 0..<100),
        ("bytes=10-", 10..<1000),
        ("bytes=-100", 900..<1000),
        ("bytes=990-5000", 990..<1000),
        ("bytes=0-0", 0..<1),
    ])
    func byteRangesClampToTheFile(_ header: String, _ expected: Range<Int>) {
        #expect(TemplateSchemeHandler.byteRange(header, size: 1000) == expected)
    }

    @Test(arguments: ["bytes=1000-", "bytes=50-10", "items=0-1", "bytes=-0", "bytes=abc"])
    func unsatisfiableRangesServeTheWholeFile(_ header: String) {
        #expect(TemplateSchemeHandler.byteRange(header, size: 1000) == nil)
    }

    @Test func pagesOutsideTheFolderGetNoAddress() {
        let handler = TemplateSchemeHandler(root: URL(fileURLWithPath: "/Library/Templates"))
        #expect(handler.url(for: URL(fileURLWithPath: "/Library/Templates/registry/a b/index.html"))?.absoluteString
            == "videro-template://template/registry/a%20b/index.html")
        #expect(handler.url(for: URL(fileURLWithPath: "/Library/Other/index.html")) == nil)
        #expect(handler.url(for: URL(fileURLWithPath: "/Library/Templates/../Other/index.html")) == nil)
    }

    @Test func readsARangeAsPartialContent() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("template-\(UUID().uuidString).js")
        try await Task.detached { try Data("0123456789".utf8).write(to: file) }.value
        defer { try? FileManager.default.removeItem(at: file) }
        let payload = try await TemplateSchemeHandler.read(file, range: "bytes=2-4")
        #expect(payload.status == 206)
        #expect(String(decoding: payload.data, as: UTF8.self) == "234")
        #expect(payload.headers["Content-Range"] == "bytes 2-4/10")
        #expect(try await TemplateSchemeHandler.read(file, range: nil).status == 200)
    }
}
