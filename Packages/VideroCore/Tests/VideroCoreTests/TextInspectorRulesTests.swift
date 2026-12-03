import Foundation
import Testing
@testable import VideroCore

@Suite("Text inspector rules")
struct TextInspectorRulesTests {
    private func measure(_ m: TextMeasurement) -> TextSize {
        TextSize(width: Double(m.text.count) * m.renderSize * 0.5, height: m.renderSize * 1.2)
    }

    private func textClip() -> Clip {
        var clip = Clip(mediaRef: "", mediaType: .text, sourceClipType: .text, startFrame: 0, durationFrames: 30)
        clip.textContent = "Hey"
        clip.textStyle = TextStyle(fontSize: 100)
        return clip
    }

    @Test(arguments: [
        (TextStyleField.fontSize, TextStyleFieldValue.number(400)),
        (.tracking, .number(.nan)),
        (.shadowOpacity, .number(1.5)),
        (.fontCase, .text("shouting")),
        (.fontName, .text("  ")),
        (.color, .color(.init(r: 2, g: 0, b: 0, a: 1))),
    ])
    func writeRefusesValuesOutsideTheFieldRange(field: TextStyleField, value: TextStyleFieldValue) {
        var style = TextStyle()
        #expect(throws: TextStyleFieldError.outOfRange(field)) { try field.write(value, to: &style) }
        #expect(style == TextStyle())
    }

    @Test func writeRefusesTheWrongKind() {
        var style = TextStyle()
        #expect(throws: TextStyleFieldError.wrongKind(.bold)) { try TextStyleField.bold.write(.number(1), to: &style) }
    }

    @Test func everyFieldRoundTripsItsOwnValue() throws {
        var style = TextStyle()
        for field in TextStyleField.allCases {
            try field.write(field.value(in: style), to: &style)
        }
        #expect(style == TextStyle())
    }

    @Test func shadowColorKeepsItsOpacityOnWriteAndReset() throws {
        var style = TextStyle()
        style.shadow.color = .init(r: 0, g: 0, b: 0, a: 0.4)
        try TextStyleField.shadowColor.write(.color(.init(r: 1, g: 0, b: 0, a: 1)), to: &style)
        #expect(style.shadow.color == .init(r: 1, g: 0, b: 0, a: 0.4))
        TextStyleField.shadowColor.reset(&style, to: TextStyle())
        #expect(style.shadow.color.a == 0.4)
    }

    @Test func fieldValueDecodesEachJSONShape() throws {
        let json = #"[true, 12.5, "Inter", {"r":1,"g":0.5,"b":0,"a":1}]"#
        let values = try JSONDecoder().decode([TextStyleFieldValue].self, from: Data(json.utf8))
        #expect(values == [.flag(true), .number(12.5), .text("Inter"), .color(.init(r: 1, g: 0.5, b: 0, a: 1))])
    }

    @Test func fieldValuesEncodeAsAnObjectKeyedByField() throws {
        let fields: [TextStyleField: TextStyleFieldValue] = [.fontSize: .number(72)]
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(fields)) as? [String: Double]
        #expect(json == ["fontSize": 72])
    }

    @Test func staticBlurChangeDropsBlurKeyframes() {
        var clip = textClip()
        clip.upsertBlurKeyframe(frame: 0, value: 4)
        clip.editTextStyle(fitToContent: false, canvasWidth: 1920, canvasHeight: 1080, measure: measure) { $0.blur = 8 }
        #expect(clip.textStyle?.blur == 8)
        #expect(clip.blurRadius(at: 10) == 8)
    }

    @Test func layoutEditRefitsTheBox() {
        var clip = textClip()
        clip.fitTextToContent(canvasWidth: 1920, canvasHeight: 1080, measure: measure)
        let width = clip.transform.width
        clip.editTextStyle(fitToContent: true, canvasWidth: 1920, canvasHeight: 1080, measure: measure) { $0.fontSize = 200 }
        #expect(clip.transform.width > width)
    }

    @Test func invertedTextDrawsPlainWhiteAndComposesAsDifference() {
        var clip = textClip()
        clip.textFillMode = .inverted
        var style = TextStyle()
        style.border.enabled = true
        style.shadow.enabled = true
        let drawn = TextFillMode.inverted.drawnStyle(style)
        #expect(drawn.color == .init(r: 1, g: 1, b: 1, a: 1) && !drawn.border.enabled && !drawn.shadow.enabled)
        #expect(clip.compositingBlendMode == .difference)
    }

    @Test(arguments: [(1, 30, 1.0), (2, 30, 60.0)])
    func fadeLimitIsOneClipLengthOrAMinute(count: Int, fps: Int, expected: Double) {
        let clips = Array(repeating: Clip(mediaRef: "a", mediaType: .audio, startFrame: 0, durationFrames: 30), count: count)
        #expect(Clip.fadeLimitSeconds(of: clips, fps: fps) == expected)
    }

    @Test func fadeSecondsRoundToWholeFrames() {
        #expect(Clip.fadeFrames(seconds: 0.51, fps: 24) == 12)
        var clip = Clip(mediaRef: "a", mediaType: .audio, startFrame: 0, durationFrames: 48)
        clip.setFade(.left, frames: 12)
        #expect(clip.fadeSeconds(.left, fps: 24) == 0.5)
    }
}
