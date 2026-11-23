import CoreImage
import Foundation
import Testing
@testable import Vidiot

@Suite("Masks")
struct MaskRenderTests {
    private let size = CGSize(width: 400, height: 200)
    private var grey: CIImage {
        CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)).cropped(to: CGRect(origin: .zero, size: size))
    }

    /// RGBA at a point given in top-left display coordinates.
    private func pixel(_ image: CIImage, x: CGFloat, y: CGFloat) -> [Float] {
        var px = [Float](repeating: 0, count: 4)
        CIContext(options: [.workingColorSpace: NSNull()]).render(
            image, toBitmap: &px, rowBytes: 16,
            bounds: CGRect(x: x, y: size.height - y - 1, width: 1, height: 1),
            format: .RGBAf, colorSpace: nil)
        return px
    }

    private func render(_ mask: ClipMask) -> CIImage {
        MaskRenderer.apply([mask], to: grey, natSize: size, preferredTransform: .identity,
                           srcHeight: size.height, atOffset: 0)
    }

    private func darkening(_ shape: ClipMask.Shape = .rectangle) -> ClipMask {
        var mask = ClipMask(shape: shape)
        mask.seed.geometry = .init(centerX: 0.5, centerY: 0.5, width: 0.5, height: 0.5, rotation: 0)
        mask.effects = [Effect.make("color.exposure", ["ev": -3])]
        return mask
    }

    @Test func effectAppliesInsideTheShapeOnly() {
        let out = render(darkening())
        #expect(pixel(out, x: 200, y: 100)[0] < 0.2)
        #expect(abs(pixel(out, x: 20, y: 20)[0] - 0.5) < 0.02)
    }

    @Test func invertedMaskAppliesOutsideTheShape() {
        var mask = darkening()
        mask.inverted = true
        let out = render(mask)
        #expect(abs(pixel(out, x: 200, y: 100)[0] - 0.5) < 0.02)
        #expect(pixel(out, x: 20, y: 20)[0] < 0.2)
    }

    @Test func geometryIsMeasuredFromTheTopLeft() {
        var mask = darkening()
        mask.seed.geometry = .init(centerX: 0.25, centerY: 0.25, width: 0.3, height: 0.3, rotation: 0)
        let out = render(mask)
        #expect(pixel(out, x: 100, y: 50)[0] < 0.2)
        #expect(abs(pixel(out, x: 100, y: 150)[0] - 0.5) < 0.02)
    }

    @Test func ellipseLeavesItsBoundingBoxCornersAlone() {
        let out = render(darkening(.ellipse))
        #expect(pixel(out, x: 200, y: 100)[0] < 0.2)
        #expect(abs(pixel(out, x: 104, y: 54)[0] - 0.5) < 0.02)
    }

    @Test func featherSoftensTheEdge() {
        var mask = darkening()
        mask.feather = 40
        let edge = pixel(render(mask), x: 100, y: 100)[0]
        #expect(edge > 0.1 && edge < 0.45)
    }

    @Test func cutOutHidesTheClipOutsideTheShape() {
        var mask = ClipMask(shape: .rectangle)
        mask.removesBackground = true
        let out = render(mask)
        #expect(pixel(out, x: 200, y: 100)[3] > 0.98)
        #expect(pixel(out, x: 20, y: 20)[3] < 0.02)
    }

    @Test func disabledOrEffectlessMasksChangeNothing() {
        var disabled = darkening()
        disabled.enabled = false
        #expect(abs(pixel(render(disabled), x: 200, y: 100)[0] - 0.5) < 0.02)
        #expect(abs(pixel(render(ClipMask(shape: .rectangle)), x: 200, y: 100)[0] - 0.5) < 0.02)
    }

    @Test func loadsAMaskSavedWithExtraFields() throws {
        let json = #"""
        {"id":"M1","seed":{"type":"rectangle","geometry":{"rotation":0.91,"width":0.985,"centerX":0.49,"centerY":0.4775,"height":0.293}},
         "feather":12,"enabled":true,"effects":[{"params":{"ev":{"value":-2.5}},"id":"E1","enabled":true,"type":"color.exposure"}],
         "inverted":true,"name":"Screen","expansion":0,"colorIndex":0,"removesBackground":false}
        """#
        let mask = try JSONDecoder().decode(ClipMask.self, from: Data(json.utf8))
        #expect(mask.name == "Screen")
        #expect(mask.inverted)
        #expect(mask.feather == 12)
        #expect(mask.seed.geometry.width == 0.985)
        #expect(mask.effects.first?.params["ev"]?.value == -2.5)
    }

    @Test func masksSaveAndLoadWithTheClip() throws {
        var clip = Fixtures.clip(start: 0, duration: 30)
        clip.masks = [darkening(.ellipse)]
        let decoded = try JSONDecoder().decode(Clip.self, from: JSONEncoder().encode(clip))
        #expect(decoded.masks == clip.masks)
    }
}

@Suite("set_masks tool")
@MainActor
struct SetMasksToolTests {
    private func harness() -> ToolHarness {
        let clip = Fixtures.clip(id: "v", start: 0, duration: 60)
        return ToolHarness(timeline: Fixtures.timeline(tracks: [Fixtures.videoTrack(clips: [clip])]))
    }

    @Test func replacesTheClipsMasks() async {
        let h = harness()
        let result = await h.runRaw("set_masks", args: [
            "clipId": "v",
            "masks": [[
                "shape": "ellipse", "centerX": 0.3, "width": 0.4, "feather": 20, "inverted": true,
                "effects": [["type": "color.exposure", "params": ["ev": -2]]],
            ]],
        ])
        #expect(result.isError == false, "\(ToolHarness.textOf(result))")
        let mask = h.editor.clipFor(id: "v")?.masks?.first
        #expect(mask?.seed.type == .ellipse)
        #expect(mask?.seed.geometry.centerX == 0.3)
        #expect(mask?.inverted == true)
        #expect(mask?.effects.first?.params["ev"]?.value == -2)

        let cleared = await h.runRaw("set_masks", args: ["clipId": "v", "masks": [Any]()])
        #expect(cleared.isError == false)
        #expect(h.editor.clipFor(id: "v")?.masks == nil)
    }

    @Test func refusesAMaskThatWouldChangeNothing() async {
        let h = harness()
        let result = await h.runRaw("set_masks", args: ["clipId": "v", "masks": [["shape": "rectangle"]]])
        #expect(result.isError == true)
        #expect(h.editor.clipFor(id: "v")?.masks == nil)
    }

    @Test func refusesUnknownEffectParams() async {
        let h = harness()
        let result = await h.runRaw("set_masks", args: [
            "clipId": "v",
            "masks": [["shape": "rectangle", "effects": [["type": "color.exposure", "params": ["nope": 1]]]]],
        ])
        #expect(result.isError == true)
    }
}
