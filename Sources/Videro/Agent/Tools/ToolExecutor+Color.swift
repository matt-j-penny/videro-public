import AVFoundation
import CoreImage
import Foundation

extension ToolExecutor {
    func applyColor(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        let projectId = editor.projectId
        return apply(try ColorTools.applyColor(editor.agentProjectState, args) { path in
            do { return try LUTLoader.store(path: path, projectId: projectId) }
            catch let e as LUTStoreError { throw ToolError(e.errorDescription ?? "Invalid LUT.") }
        }, to: editor)
    }

    /// Measures color scopes of a clip's current graded look (clipId) or a raw media asset
    /// (mediaRef), with the rendered frame. With `reference`, also measures that asset (raw)
    /// and returns the subject−reference gap.
    func inspectColor(_ editor: EditorViewModel, _ args: [String: Any]) async throws -> ToolResult {
        let plan = try ColorTools.inspectColorPlan(editor.agentProjectState, args)
        let (image, scopes) = try await measured(plan.subject, editor: editor)
        var blocks: [ToolResult.Block] = []
        if let jpeg = Self.encodeJPEG(image) {
            blocks.append(.image(base64: jpeg.base64EncodedString(), mediaType: "image/jpeg"))
        }
        var referenceScopes: Scopes?
        if let reference = plan.reference {
            let (refImage, refScopes) = try await measured(reference, editor: editor)
            if let jpeg = Self.encodeJPEG(refImage) {
                blocks.append(.image(base64: jpeg.base64EncodedString(), mediaType: "image/jpeg"))
            }
            referenceScopes = refScopes
        }
        blocks.append(.text(try ColorTools.inspectColorReply(plan: plan, subject: scopes, reference: referenceScopes)))
        return ToolResult(content: blocks, isError: false)
    }

    private func measured(_ subject: ColorTools.InspectSubject, editor: EditorViewModel) async throws -> (CIImage, Scopes) {
        switch subject {
        case .clip(let clipId, let offset, let sourceFrame):
            guard let clip = editor.clipFor(id: clipId) else { throw ToolError("Clip not found: \(clipId)") }
            guard let srcURL = editor.mediaResolver.resolveURL(for: clip.mediaRef) else {
                throw ToolError("Could not resolve a source URL for clip \(clipId).")
            }
            let fps = Double(editor.timeline.fps)
            guard let frame = await Self.frameImage(url: srcURL, type: clip.mediaType, atSeconds: sourceFrame / max(1, fps)) else {
                throw ToolError("Could not decode a frame for clip \(clipId).")
            }
            // Match the render path: crop to the visible region before grading (FrameRenderer crops first).
            let cropped = Self.cropping(frame, crop: clip.cropAt(frame: clip.startFrame + offset))
            let graded = Self.applyingEffects(cropped, clip: clip, atOffset: offset)
            guard let scopes = ColorScopes.measure(graded) else { throw ToolError("Could not measure the clip frame.") }
            return (graded, scopes)
        case .media(let mediaRef, let seconds):
            let media = try asset(mediaRef, editor: editor)
            guard let url = editor.mediaResolver.resolveURL(for: mediaRef) else {
                throw ToolError("Could not resolve a URL for \(mediaRef).")
            }
            guard let image = await Self.frameImage(url: url, type: media.type, atSeconds: seconds),
                  let scopes = ColorScopes.measure(image) else {
                throw ToolError("Could not measure \(mediaRef).")
            }
            return (image, scopes)
        }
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
}
