import CoreImage
import Foundation
import Testing
@testable import Videro

@Suite("TextAnimation — effect, delivery, highlight")
struct TextAnimationModelTests {
    private func decode(_ json: String) throws -> TextAnimation {
        try JSONDecoder().decode(TextAnimation.self, from: Data(json.utf8))
    }

    @Test func decodesEffectAndDeliveryWithNoHighlight() throws {
        let anim = try decode(#"{"effect":"pop","delivery":"word","highlight":"none"}"#)
        #expect(anim.effect == .pop)
        #expect(anim.delivery == .word)
        #expect(anim.highlight == nil)
        #expect(anim.isPerWord)
    }

    @Test func decodesHighlightColour() throws {
        let anim = try decode(#"{"effect":"none","delivery":"word","highlight":{"r":1,"g":0,"b":0,"a":1}}"#)
        #expect(anim.highlight == TextStyle.RGBA(r: 1, g: 0, b: 0, a: 1))
        #expect(anim.isActive)
        #expect(anim.preset == .highlightPop)
    }

    @Test func decodesProjectsSavedWithPresets() throws {
        #expect(try decode(#"{"preset":"popIn","perWordFrames":8}"#) == TextAnimation(effect: .pop, delivery: .clip, perWordFrames: 8))
        #expect(try decode(#"{"preset":"wordSlide"}"#).delivery == .word)
        let block = try decode(#"{"preset":"highlightBlock","highlight":{"r":0,"g":1,"b":0,"a":1}}"#)
        #expect(block.highlightStyle == .block)
        #expect(block.highlight == TextStyle.RGBA(r: 0, g: 1, b: 0, a: 1))
    }

    @Test func roundTripsThroughJSON() throws {
        let anim = TextAnimation(effect: .rise, delivery: .word, highlight: TextAnimation.defaultHighlight, highlightStyle: .block, perWordFrames: 4)
        #expect(try JSONDecoder().decode(TextAnimation.self, from: JSONEncoder().encode(anim)) == anim)
        let plain = TextAnimation(effect: .fade)
        #expect(try JSONDecoder().decode(TextAnimation.self, from: JSONEncoder().encode(plain)) == plain)
    }

    @Test func everyPresetSurvivesSetThenGet() {
        for preset in TextAnimation.Preset.allCases {
            #expect(TextAnimation(preset: preset).preset == preset)
        }
    }

    @Test func wholeClipEffectsAnimateTheClipNotTheWords() {
        let anim = TextAnimation(effect: .fade, delivery: .clip, perWordFrames: 10)
        #expect(TextAnimator.clipEntry(anim, rel: 0).opacity == 0)
        #expect(TextAnimator.clipEntry(anim, rel: 10).opacity == 1)
        let word = WordTiming(text: "hi", startFrame: 20, endFrame: 30)
        #expect(TextAnimator.wordState(anim, word: word, nextWord: nil, rel: 0, base: .init(r: 1, g: 1, b: 1, a: 1)).opacity == 1)
    }

    @Test func wordDeliveryHoldsEachWordBackUntilItsTime() {
        let anim = TextAnimation(effect: .pop, delivery: .word, perWordFrames: 6)
        let word = WordTiming(text: "hi", startFrame: 20, endFrame: 30)
        let white = TextStyle.RGBA(r: 1, g: 1, b: 1, a: 1)
        let before = TextAnimator.wordState(anim, word: word, nextWord: nil, rel: 10, base: white)
        let after = TextAnimator.wordState(anim, word: word, nextWord: nil, rel: 40, base: white)
        #expect(before.opacity == 0)
        #expect(before.scale < 1)
        #expect(after.opacity == 1)
        #expect(after.scale == 1)
        #expect(TextAnimator.clipEntry(anim, rel: 0) == .identity)
    }

    @Test func highlightLightsTheSpokenWordThenReleasesIt() {
        let red = TextStyle.RGBA(r: 1, g: 0, b: 0, a: 1)
        let white = TextStyle.RGBA(r: 1, g: 1, b: 1, a: 1)
        let anim = TextAnimation(highlight: red)
        let first = WordTiming(text: "a", startFrame: 0, endFrame: 10)
        let second = WordTiming(text: "b", startFrame: 10, endFrame: 20)
        #expect(TextAnimator.wordState(anim, word: first, nextWord: second, rel: 8, base: white).color == red)
        #expect(TextAnimator.wordState(anim, word: first, nextWord: second, rel: 19, base: white).color == white)
        #expect(TextAnimator.wordState(anim, word: second, nextWord: nil, rel: 2, base: white).color != red)
    }

    @Test func blockHighlightDrawsBehindTheWordAndKeepsItsColour() {
        let red = TextStyle.RGBA(r: 1, g: 0, b: 0, a: 1)
        let white = TextStyle.RGBA(r: 1, g: 1, b: 1, a: 1)
        let anim = TextAnimation(highlight: red, highlightStyle: .block)
        let word = WordTiming(text: "a", startFrame: 0, endFrame: 10)
        let state = TextAnimator.wordState(anim, word: word, nextWord: nil, rel: 8, base: white)
        #expect(state.color == white)
        #expect(state.bgColor == red)
    }
}

@Suite("Word styles")
struct WordStyleTests {
    private let white = TextStyle.RGBA(r: 1, g: 1, b: 1, a: 1)
    private let blue = TextStyle.RGBA(r: 0, g: 0, b: 1, a: 1)

    @Test func styledWordOverridesTheClipColourWithoutAnyAnimation() {
        let word = WordTiming(text: "a", startFrame: 0, endFrame: 10)
        let style = WordStyle(color: blue, background: white, opacity: 0.5)
        let state = TextAnimator.wordState(nil, word: word, nextWord: nil, rel: 0, base: white, wordStyle: style)
        #expect(state.color == blue)
        #expect(state.bgColor == white)
        #expect(state.opacity == 0.5)
    }

    @Test func wordOpacityMultipliesWithItsArrival() {
        let anim = TextAnimation(effect: .fade, delivery: .word, perWordFrames: 6)
        let word = WordTiming(text: "a", startFrame: 0, endFrame: 10)
        let state = TextAnimator.wordState(anim, word: word, nextWord: nil, rel: 30, base: white, wordStyle: WordStyle(opacity: 0.5))
        #expect(state.opacity == 0.5)
    }

    @Test func stylesSaveAndLoadWithTheClip() throws {
        var clip = Fixtures.clip(mediaRef: "text", mediaType: .text, start: 0, duration: 30)
        clip.textContent = "one two three"
        clip.wordStyles = [1: WordStyle(color: blue)]
        let decoded = try JSONDecoder().decode(Clip.self, from: JSONEncoder().encode(clip))
        #expect(decoded.wordStyles == [1: WordStyle(color: blue)])
    }

    @Test func loadsStylesKeyedByWordIndexStrings() throws {
        let json = #"{"mediaRef":"text","mediaType":"text","startFrame":0,"durationFrames":30,"textContent":"a b c d","wordStyles":{"3":{"color":{"r":0,"g":0,"b":1,"a":1}}}}"#
        let clip = try JSONDecoder().decode(Clip.self, from: Data(json.utf8))
        #expect(clip.wordStyles == [3: WordStyle(color: blue)])
    }

    @Test func changingTheTextDropsStylesForWordsThatAreGone() {
        var clip = Fixtures.clip(mediaRef: "text", mediaType: .text, start: 0, duration: 30)
        clip.textContent = "one two three"
        clip.wordStyles = [0: WordStyle(color: blue), 2: WordStyle(color: blue)]
        clip.textContent = "one two"
        clip.pruneWordStyles()
        #expect(clip.wordStyles == [0: WordStyle(color: blue)])
        clip.textContent = ""
        clip.pruneWordStyles()
        #expect(clip.wordStyles == nil)
    }

    @Test func styledWordsChangeTheRenderedPixels() throws {
        var clip = Fixtures.clip(mediaRef: "text", mediaType: .text, start: 0, duration: 30)
        clip.textContent = "one two"
        let size = CGSize(width: 640, height: 360)
        let plain = try #require(TextFrameRenderer.image(clip: clip, frame: 0, renderSize: size))
        clip.wordStyles = [1: WordStyle(color: blue)]
        let styled = try #require(TextFrameRenderer.image(clip: clip, frame: 0, renderSize: size))
        func blueness(_ image: CIImage) -> Float {
            var px = [Float](repeating: 0, count: 4)
            let average = image.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: image.extent)])
            CIContext(options: [.workingColorSpace: NSNull()]).render(
                average, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                format: .RGBAf, colorSpace: nil)
            return px[2] - px[0]
        }
        #expect(blueness(styled) > blueness(plain) + 0.0005)
    }
}
