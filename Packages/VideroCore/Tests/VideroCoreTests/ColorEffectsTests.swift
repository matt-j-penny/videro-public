import Foundation
import Testing
import VideroCore

@Suite("Color, effects and masks")
struct ColorEffectsTests {
    private func clip(_ effects: [Effect]? = nil, start: Int = 0) -> Clip {
        var clip = Clip(id: "c1", mediaRef: "m1", startFrame: start, durationFrames: 100)
        clip.effects = effects
        return clip
    }

    private func project(_ clips: [Clip]) -> AgentProjectState {
        let timeline = Timeline(name: "Main", fps: 30, tracks: [Track(type: .video, clips: clips)])
        let media = [MediaInfo(id: "m1", type: .video, durationSeconds: 10, hasAudio: false)]
        return AgentProjectState(timeline: timeline, timelines: [timeline], currentFrame: 0, multicamGroups: [],
                                 media: media, manifest: MediaManifest(), ripplesMarkers: true)
    }

    @Test func lookEvaluatesKeyframedParamsAtTheClipRelativeFrame() {
        var exposure = Effect.make("color.exposure")
        exposure.params["ev"] = EffectParam(value: 0, track: KeyframeTrack(keyframes: [
            Keyframe(frame: 0, value: 0, interpolationOut: .linear), Keyframe(frame: 10, value: 2),
        ]))
        let look = clip([exposure], start: 50).look(at: 55)
        #expect(look.effects.count == 1)
        #expect(look.effects[0].values["ev"] == 1)
        #expect(look.effects[0].linearizes)
    }

    @Test func lookClampsToTheParamRangeAndKeepsStackOrder() {
        let look = clip([Effect.make("stylize.vignette", ["amount": 5]), Effect.make("color.contrast", ["amount": 1.2])]).look(at: 0)
        #expect(look.effects.map(\.type) == ["stylize.vignette", "color.contrast"])
        #expect(look.effects[0].values["amount"] == 1)
    }

    @Test func lookDropsDisabledUnknownAndIdentityPasses() {
        var disabled = Effect.make("color.saturation", ["amount": 0.5])
        disabled.enabled = false
        let neutralWheels = EffectCatalog.spec(id: "color.wheels")!.makeEffect()
        var flatCurve = Effect(type: "color.curves")
        flatCurve.params["curve"] = EffectParam(string: GradeCurve().encoded())
        let look = clip([disabled, Effect.make("nope"), neutralWheels, flatCurve, Effect(type: "color.lut")]).look(at: 0)
        #expect(look.effects.isEmpty)
    }

    @Test func lookCarriesCurveTablesWheelCoefficientsAndTheWhiteBalanceMatrix() {
        var effects: [Effect] = []
        effects.setCurve(.master, points: [CurvePoint(x: 0, y: 0.1), CurvePoint(x: 1, y: 1)])
        effects.upsertParam(effectId: "color.wheels", key: "gain_m", value: 1.2)
        effects.upsertParam(effectId: "color.temperature", key: "temperature", value: 5000)
        let look = clip(effects).look(at: 0)
        let curves = look.effects.first { $0.type == "color.curves" }
        #expect(curves?.table?.count == CurveTables.width * 8)
        #expect(curves?.table?[CurveTables.width * 4] == 0.1)
        #expect(look.effects.first { $0.type == "color.wheels" }?.wheels?.gain == [1.2, 1.2, 1.2])
        #expect(look.effects.first { $0.type == "color.temperature" }?.matrix?.count == 9)
    }

    @Test func textLooksUseTheStyleBlurOnTheReferenceCanvas() {
        var text = Clip(mediaRef: "", mediaType: .text, sourceClipType: .text, startFrame: 0, durationFrames: 10)
        text.textStyle = TextStyle()
        text.textStyle?.blur = 6
        let look = text.look(at: 0)
        #expect(look.effects.map(\.type) == ["blur.gaussian"])
        #expect(look.effects[0].values["radius"] == 6)
        #expect(look.spatialReferenceHeight == TextLayout.referenceCanvasHeight)
    }

    @Test func neutralWhiteBalanceIsTheIdentity() {
        let m = WhiteBalance.matrix(temperature: 6500, tint: 0)
        for (i, v) in m.enumerated() { #expect(abs(v - (i % 4 == 0 ? 1 : 0)) < 1e-9) }
    }

    @Test(arguments: [
        (9000.0, 0.0, [1.0553, 0.0662, 0.0147, -0.0050, 0.9868, 0.0110, -0.0055, -0.0177, 0.7882]),
        (5000.0, -30.0, [0.9069, -0.1549, -0.0185, 0.0123, 1.0699, -0.0036, 0.0042, 0.0093, 1.1423]),
    ])
    func whiteBalanceTracksCoreImageWithinTolerance(temperature: Double, tint: Double, coreImage: [Double]) {
        let m = WhiteBalance.matrix(temperature: temperature, tint: tint)
        for (v, expected) in zip(m, coreImage) { #expect(abs(v - expected) < 0.025) }
    }

    @Test func paramReturningToDefaultRemovesTheEffect() {
        var effects: [Effect] = []
        effects.upsertParam(effectId: "color.exposure", key: "ev", value: 0)
        #expect(effects.isEmpty)
        effects.upsertParam(effectId: "stylize.grain", key: "amount", value: 0.3)
        effects.upsertParam(effectId: "color.exposure", key: "ev", value: 1)
        #expect(effects.map(\.type) == ["color.exposure", "stylize.grain"])
        effects.upsertParam(effectId: "color.exposure", key: "ev", value: 0)
        #expect(effects.map(\.type) == ["stylize.grain"])
    }

    @Test func lutAndInvertEditsKeepCanonicalOrder() {
        var effects = [Effect.make("stylize.glow", ["intensity": 0.5])]
        effects.setLUT(path: "/a.cube")
        effects.setLUTIntensity(0.4)
        effects.setInvert(true)
        #expect(effects.map(\.type) == ["color.lut", "stylize.invert", "stylize.glow"])
        #expect(effects.lutPath == "/a.cube")
        effects.setInvert(false)
        #expect(!effects.contains { $0.type == "stylize.invert" })
    }

    @Test func cubeParsingNormalizesTheDomain() throws {
        let lut = try #require(CubeLUT.parse("LUT_3D_SIZE 2\nDOMAIN_MAX 2 2 2\n0 0 0\n2 0 0\n0 2 0\n2 2 0\n0 0 2\n2 0 2\n0 2 2\n2 2 2\n"))
        #expect(lut.dimension == 2)
        #expect(Array(lut.rgba[4..<8]) == [1, 0, 0, 1])
        #expect(CubeLUT.parse("LUT_1D_SIZE 2\n0 0 0\n1 1 1") == nil)
    }

    @Test func scopesMeasureBalanceAndClipping() throws {
        let pixels: [UInt8] = [255, 0, 0, 255, 0, 0, 0, 255]
        let scopes = try #require(ColorScopes.measure(rgba: pixels))
        #expect(scopes.clipLow == 0.5)
        #expect(scopes.warmCoolBias == 0.5)
        #expect(scopes.hueHistogram[0] == 1)
    }

    @Test func applyEffectMergesClampsAndRefusesColorTypes() throws {
        let edit = try ColorTools.applyEffect(project([clip()]), [
            "clipIds": ["c1"], "effects": [["type": "stylize.glow", "params": ["intensity": 3]]],
        ])
        let effects = try #require(edit.timeline.clip(id: "c1")?.effects)
        #expect(effects.map(\.type) == ["stylize.glow"])
        #expect(effects[0].params["intensity"]?.value == 1)
        #expect(throws: ToolError.self) {
            try ColorTools.applyEffect(project([clip()]), ["clipIds": ["c1"], "effects": [["type": "color.exposure"]]])
        }
    }

    @Test func applyColorMergesKnobsAndStoresTheLUTFirst() throws {
        var stored: [String] = []
        let edit = try ColorTools.applyColor(project([clip([Effect.make("stylize.grain", ["amount": 0.2])])]), [
            "clipIds": ["c1"], "exposure": 0.5, "lut": ["path": "/in.cube", "strength": 0.5],
        ]) { stored.append($0); return "/stored.cube" }
        let effects = try #require(edit.timeline.clip(id: "c1")?.effects)
        #expect(stored == ["/in.cube"])
        #expect(effects.first?.type == "stylize.grain")
        #expect(effects.contains { $0.type == "color.exposure" && $0.params["ev"]?.value == 0.5 })
        #expect(effects.lutPath == "/stored.cube")
    }

    @Test func setMasksNeedsAnEffectOrCutOut() throws {
        #expect(throws: ToolError.self) {
            try ColorTools.setMasks(project([clip()]), ["clipId": "c1", "masks": [["shape": "ellipse"]]])
        }
        let edit = try ColorTools.setMasks(project([clip()]), [
            "clipId": "c1", "masks": [["shape": "ellipse", "feather": 20, "effects": [["type": "color.exposure", "params": ["ev": -1]]]]],
        ])
        let masks = try #require(edit.timeline.clip(id: "c1")?.masks)
        #expect(masks.first?.seed.type == .ellipse)
        let look = try #require(edit.timeline.clip(id: "c1")).look(at: 0)
        #expect(look.masks.first?.effects.first?.values["ev"] == -1)
    }

    @Test func inspectColorPlansTheClipMidpoint() throws {
        let plan = try ColorTools.inspectColorPlan(project([clip()]), ["clipId": "c1", "reference": "m1"])
        #expect(plan.subject == .clip(id: "c1", offset: 50, sourceFrame: 50))
        #expect(plan.reference == .media(id: "m1", seconds: 5))
    }

    @Test func setBlurKeysAnAnimatedBlurAndOtherwiseSetsTheStaticRadius() {
        var clip = Clip(id: "c1", mediaRef: "m1", startFrame: 10, durationFrames: 100)
        clip.setBlur(5, at: 20)
        #expect(clip.blurRadius(at: 20) == 5 && clip.blurKeyframeTrack == nil)
        clip.setBlurKeyframeTrack(KeyframeTrack(keyframes: [Keyframe(frame: 0, value: 0), Keyframe(frame: 50, value: 10)]))
        clip.setBlur(20, at: 30)
        #expect(clip.blurRadius(at: 30) == 20)
        #expect(clip.blurKeyframeTrack?.keyframes.map(\.frame) == [0, 20, 50])
    }
}
