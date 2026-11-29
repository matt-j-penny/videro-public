import AVFoundation
import CoreImage
import Foundation

extension ToolExecutor {
    func applyColor(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        let colorDict = args["color"] as? [String: Any]
        var knobArgs = args
        knobArgs.removeValue(forKey: "color")
        let input: ApplyColorInput = try decodeToolArgs(knobArgs, path: "apply_color")
        guard !input.clipIds.isEmpty else { throw ToolError("clipIds is empty.") }
        if let colorDict {
            guard !input.hasAnyParam, input.reset != true else {
                throw ToolError("'color' pastes a complete grade — don't combine it with individual knobs or reset.")
            }
            try validateUnknownKeys(colorDict, allowed: GradeState.colorObjectAllowedKeys, path: "apply_color.color")
        } else {
            guard input.hasAnyParam || (input.reset ?? false) else { throw ToolError("No grade parameters provided.") }
        }
        for id in input.clipIds {
            guard let clip = editor.clipFor(id: id) else { throw ToolError("Clip not found: \(id)") }
            guard clip.mediaType == .video || clip.mediaType == .image else {
                throw ToolError("Clip \(id) is a \(clip.mediaType.rawValue) clip; apply_color needs a video or image clip.")
            }
        }
        // LUT file I/O up front so it can throw before mutating.
        func storeLUT(_ path: String) throws -> String {
            do { return try LUTLoader.store(path: path, projectId: editor.projectId) }
            catch let e as LUTStoreError { throw ToolError(e.errorDescription ?? "Invalid LUT.") }
        }
        var lutDestPath: String?
        if let path = input.lut?.path, !path.isEmpty {
            lutDestPath = try storeLUT(path)
        }
        var pastedStack: [Effect]?
        if let colorDict {
            var pasted = GradeState(colorDict: colorDict)
            if let path = pasted.lutPath, !path.isEmpty { pasted.lutPath = try storeLUT(path) }
            pasted.lutIntensity = pasted.lutIntensity.map { min(1, max(0, $0)) }
            pastedStack = pasted.buildStack()
        }
        let reset = input.reset ?? false
        let snapshot = timelineSnapshot(editor)
        let actionName = input.clipIds.count == 1 ? "Color Grade (Agent)" : "Color Grade ×\(input.clipIds.count) (Agent)"
        editor.undo.perform(actionName) {
            editor.mutateClips(ids: Set(input.clipIds), actionName: actionName) { clip in
                let nonColor = (clip.effects ?? []).filter { !$0.type.hasPrefix("color.") }
                if let pastedStack {
                    clip.effects = nonColor + pastedStack
                    return
                }
                let disabledColor = reset ? []
                    : Set((clip.effects ?? []).filter { $0.type.hasPrefix("color.") && !$0.enabled }.map(\.type))
                var state = GradeState(effects: reset ? nil : clip.effects)
                state.apply(input, lutDestPath: lutDestPath)
                var color = state.buildStack()
                for i in color.indices where disabledColor.contains(color[i].type) { color[i].enabled = false }
                clip.effects = nonColor + color
            }
        }
        return mutationResult(editor, since: snapshot, touched: input.clipIds)
    }

    fileprivate struct InspectColorInput: DecodableToolArgs {
        let clipId: String?
        let mediaRef: String?
        let atFrame: Int?
        let reference: String?
        static let allowedKeys: Set<String> = ["clipId", "mediaRef", "atFrame", "reference"]
    }

    /// Measures color scopes of a clip's current graded look (clipId) or a raw media asset
    /// (mediaRef), with the rendered frame. With `reference`, also measures that asset (raw)
    /// and returns the subject−reference gap.
    func inspectColor(_ editor: EditorViewModel, _ args: [String: Any]) async throws -> ToolResult {
        let input: InspectColorInput = try decodeToolArgs(args, path: "inspect_color")

        let image: CIImage, scopes: Scopes, subjectKey: String
        if let clipId = input.clipId {
            (image, scopes) = try await gradedClip(clipId, atFrame: input.atFrame, editor: editor)
            subjectKey = "clip"
        } else if let mediaRef = input.mediaRef {
            (image, scopes) = try await rawAsset(mediaRef, editor: editor, label: "Media")
            subjectKey = "media"
        } else {
            throw ToolError("Provide either clipId (measures the graded clip) or mediaRef (measures the raw asset).")
        }

        var blocks: [ToolResult.Block] = []
        if let jpeg = Self.encodeJPEG(image) {
            blocks.append(.image(base64: jpeg.base64EncodedString(), mediaType: "image/jpeg"))
        }
        var payload: [String: Any] = [subjectKey: Self.readout(scopes)]

        if let reference = input.reference {
            let (refImage, refScopes) = try await rawAsset(reference, editor: editor, label: "Reference")
            if let jpeg = Self.encodeJPEG(refImage) {
                blocks.append(.image(base64: jpeg.base64EncodedString(), mediaType: "image/jpeg"))
            }
            payload["reference"] = Self.readout(refScopes)
            payload["gap"] = Self.gap(current: scopes, reference: refScopes)
        }

        guard let json = agentJSONString(payload) else { throw ToolError("Failed to encode scopes.") }
        blocks.append(.text(json))
        return ToolResult(content: blocks, isError: false)
    }

    /// The clip's graded look (existing effects applied) at a representative frame.
    private func gradedClip(_ clipId: String, atFrame: Int?, editor: EditorViewModel) async throws -> (CIImage, Scopes) {
        guard let clip = editor.clipFor(id: clipId) else { throw ToolError("Clip not found: \(clipId)") }
        guard clip.mediaType == .video || clip.mediaType == .image else {
            throw ToolError("Clip \(clipId) is a \(clip.mediaType.rawValue) clip; inspect_color needs a video or image clip.")
        }
        _ = try asset(clip.mediaRef, editor: editor, label: "Clip source")   // validates the asset exists
        guard let srcURL = editor.mediaResolver.resolveURL(for: clip.mediaRef) else {
            throw ToolError("Could not resolve a source URL for clip \(clipId).")
        }
        // trim/duration are timeline-fps frame counts (CompositionBuilder uses timeline.fps as the
        // source timescale), so convert to source seconds with timeline.fps, not the media's own fps.
        let fps = Double(editor.timeline.fps)
        let sourceFrame: Double
        let offset: Int   // clip-relative frame (0…durationFrames-1), drives keyframed/animated effects
        if let f = atFrame {
            offset = max(0, min(clip.durationFrames - 1, f - clip.startFrame))
            sourceFrame = Double(clip.trimStartFrame) + Double(offset) * clip.speed
        } else {
            offset = clip.durationFrames / 2
            sourceFrame = Double(clip.trimStartFrame) + Double(clip.sourceFramesConsumed) / 2
        }
        guard let frame = await Self.frameImage(url: srcURL, type: clip.mediaType, atSeconds: sourceFrame / max(1, fps)) else {
            throw ToolError("Could not decode a frame for clip \(clipId).")
        }
        // Match the render path: crop to the visible region before grading (FrameRenderer crops first).
        let cropped = Self.cropping(frame, crop: clip.cropAt(frame: clip.startFrame + offset))
        let graded = Self.applyingEffects(cropped, clip: clip, atOffset: offset)
        guard let scopes = ColorScopes.measure(graded) else { throw ToolError("Could not measure the clip frame.") }
        return (graded, scopes)
    }

    /// A raw media asset's frame (no effects), at its midpoint.
    private func rawAsset(_ mediaRef: String, editor: EditorViewModel, label: String) async throws -> (CIImage, Scopes) {
        let media = try asset(mediaRef, editor: editor, label: label)
        guard media.type == .video || media.type == .image else {
            throw ToolError("\(label) \(mediaRef) is a \(media.type.rawValue) asset; inspect_color needs a video or image asset.")
        }
        guard let url = editor.mediaResolver.resolveURL(for: mediaRef) else {
            throw ToolError("Could not resolve a URL for \(mediaRef).")
        }
        guard let image = await Self.frameImage(url: url, type: media.type, atSeconds: media.duration / 2),
              let scopes = ColorScopes.measure(image) else {
            throw ToolError("Could not measure \(mediaRef).")
        }
        return (image, scopes)
    }

    // MARK: - Color helpers

    fileprivate static func frameImage(url: URL, type: ClipType, atSeconds: Double) async -> CIImage? {
        if type == .image { return CIImage(contentsOf: url, options: [.colorSpace: NSNull()]) }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        let tolerance = CMTime(seconds: 1, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        let time = CMTime(seconds: max(0, atSeconds), preferredTimescale: 600)
        guard let cg = try? await generator.image(at: time).image else { return nil }
        return CIImage(cgImage: cg, options: [.colorSpace: NSNull()])
    }

    /// Crops a display-oriented frame to its visible region (insets are display-space, CI origin is bottom-left).
    fileprivate static func cropping(_ image: CIImage, crop: Crop) -> CIImage {
        guard !crop.isIdentity else { return image }
        let e = image.extent
        guard e.width > 0, e.height > 0, e.width.isFinite, e.height.isFinite else { return image }
        return image.cropped(to: CGRect(
            x: e.origin.x + crop.left * e.width,
            y: e.origin.y + crop.bottom * e.height,
            width: max(1, crop.visibleWidthFraction * e.width),
            height: max(1, crop.visibleHeightFraction * e.height)))
    }

    static func applyingEffects(_ image: CIImage, clip: Clip, atOffset offset: Int) -> CIImage {
        guard let effects = clip.effects, !effects.isEmpty else { return image }
        var out = image.unpremultiplyingAlpha()
        for effect in effects where effect.enabled {
            guard let descriptor = EffectRegistry.descriptor(id: effect.type) else { continue }
            out = descriptor.render(out, effect: effect, atOffset: offset)
        }
        return out.premultiplyingAlpha()
    }

    fileprivate static func encodeJPEG(_ image: CIImage) -> Data? {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0,
              let cg = ColorScopes.context.createCGImage(
                image, from: extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else { return nil }
        return ImageEncoder.encodeJPEG(cg, quality: 0.8)
    }

    // NSDecimalNumber so JSONSerialization renders clean 3-decimal values, not float noise.
    private static func r3(_ v: Float) -> NSDecimalNumber { NSDecimalNumber(string: String(format: "%.3f", Double(v))) }
    private static func rgb(_ v: SIMD3<Float>) -> [NSDecimalNumber] { [r3(v.x), r3(v.y), r3(v.z)] }

    private static func readout(_ s: Scopes) -> [String: Any] {
        [
            "luma": [
                "black": r3(s.lumaBlack), "white": r3(s.lumaWhite), "mean": r3(s.lumaMean),
                "clipLowPct": r3(s.clipLow * 100), "clipHighPct": r3(s.clipHigh * 100),
                "histogram16": s.lumaHistogram.map { r3($0) },
            ],
            "meanRGB": rgb(s.meanRGB),
            "blackRGB": rgb(s.blackRGB), "whiteRGB": rgb(s.whiteRGB),
            "zones": ["shadows": rgb(s.shadowRGB), "mids": rgb(s.midRGB), "highs": rgb(s.highRGB)],
            "saturation": r3(s.saturationMean),
            "balance": ["warmCool": r3(s.warmCoolBias), "greenMagenta": r3(s.greenMagentaBias)],
            "hueHistogram12": s.hueHistogram.map { r3($0) },
            "colorfulPct": r3(s.colorfulPct * 100),
        ]
    }

    /// current − reference for the key metrics, plus knob-mapped hints.
    private static func gap(current c: Scopes, reference r: Scopes) -> [String: Any] {
        var hints: [String] = []
        let db = c.lumaBlack - r.lumaBlack
        if abs(db) > 0.03 { hints.append(db > 0 ? "blacks higher than ref → lower 'blacks' / deepen shadows" : "blacks lower than ref → raise 'blacks'") }
        let dw = c.warmCoolBias - r.warmCoolBias
        if abs(dw) > 0.03 { hints.append(dw > 0 ? "warmer than ref → cooler 'temperature'" : "cooler than ref → warmer 'temperature'") }
        let dg = c.greenMagentaBias - r.greenMagentaBias
        if abs(dg) > 0.02 { hints.append(dg > 0 ? "greener than ref → 'tint' toward magenta" : "more magenta than ref → 'tint' toward green") }
        let dsat = c.saturationMean - r.saturationMean
        if abs(dsat) > 0.03 { hints.append(dsat > 0 ? "more saturated than ref → lower 'saturation'" : "less saturated than ref → raise 'saturation'") }
        return [
            "lumaBlack": r3(db), "lumaWhite": r3(c.lumaWhite - r.lumaWhite), "lumaMean": r3(c.lumaMean - r.lumaMean),
            "warmCool": r3(dw), "greenMagenta": r3(dg), "saturation": r3(dsat),
            "shadowsRGB": rgb(c.shadowRGB - r.shadowRGB),
            "midsRGB": rgb(c.midRGB - r.midRGB),
            "highsRGB": rgb(c.highRGB - r.highRGB),
            "hints": hints,
        ]
    }
}
