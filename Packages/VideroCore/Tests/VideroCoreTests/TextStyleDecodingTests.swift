import Foundation
import Testing
@testable import VideroCore

@Suite("TextStyle decoding")
struct TextStyleDecodingTests {
    @Test func missingTraitsDecodeAsRegularWhateverTheFontName() throws {
        let json = #"{"fontName": "Helvetica-BoldOblique", "fontSize": 48}"#
        let style = try JSONDecoder().decode(TextStyle.self, from: Data(json.utf8))
        #expect(style.fontName == "Helvetica-BoldOblique")
        #expect(!style.isBold)
        #expect(!style.isItalic)
    }

    @Test func roundTripPreservesTraits() throws {
        var style = TextStyle()
        style.isBold = true
        style.isItalic = true
        let decoded = try JSONDecoder().decode(TextStyle.self, from: JSONEncoder().encode(style))
        #expect(decoded == style)
    }
}
