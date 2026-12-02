import Foundation
import VideroCore

/// `{"callback":"renderLook",…}`: the app decodes a frame, renders `look` over it with the preview compositor,
/// and answers with a JPEG of the result and the result resampled to the scope grid as RGBA8.
struct RenderLookCallback: Encodable {
    var callback = "renderLook"
    var id: Int
    var path: String
    var mediaType: String
    var sourceSeconds: Double
    var sourceWidth: Int?
    var sourceHeight: Int?
    var look: LayerLook?
    var gridEdge = ColorScopes.gridEdge
    /// The look's LUTs by path, since the engine can't answer `lut` while it waits on this callback.
    var luts: [String: AdjustReply] = [:]
}

struct RenderLookReply: Decodable {
    var jpeg: String?
    var pixels: String?
    var error: String?
}

extension Engine {
    /// inspect_color: VideroCore plans and reads out the frames; the app renders them as its preview does.
    func inspectColor(_ project: AgentProjectState, _ args: [String: Any], requestId: Int) throws -> (text: String, images: [AgentImage]) {
        let plan = try ColorTools.inspectColorPlan(project, args)
        let (subjectImage, subject) = try measure(plan.subject, project: project, requestId: requestId)
        var images = [subjectImage]
        var reference: Scopes?
        if let ref = plan.reference {
            let (image, scopes) = try measure(ref, project: project, requestId: requestId)
            images.append(image)
            reference = scopes
        }
        return (try ColorTools.inspectColorReply(plan: plan, subject: subject, reference: reference), images)
    }

    private func measure(_ subject: ColorTools.InspectSubject, project: AgentProjectState, requestId: Int) throws -> (AgentImage, Scopes) {
        var callback: RenderLookCallback
        switch subject {
        case .clip(let clipId, let offset, let sourceFrame):
            guard let clip = project.timeline.clip(id: clipId) else { throw ToolError("Clip not found: \(clipId)") }
            let entry = try mediaEntry(clip.mediaRef, label: "Clip source")
            guard let path = file(of: entry) else { throw ToolError("Could not resolve a source URL for clip \(clipId).") }
            // As on the Mac: crop and effects, without masks or edges.
            var look = clip.look(at: clip.startFrame + offset)
            look.masks = []
            look.edgeRounding = 0
            look.edgeSoftness = 0
            callback = RenderLookCallback(id: requestId, path: path, mediaType: clip.mediaType.rawValue,
                                          sourceSeconds: clip.mediaType == .image ? 0 : sourceFrame / Double(max(1, project.timeline.fps)),
                                          sourceWidth: entry.sourceWidth, sourceHeight: entry.sourceHeight, look: look)
            for path in Set(look.effects.compactMap(\.lutPath)) {
                if let lut = CubeLUT.load(path: path) { callback.luts[path] = AdjustReply(lut) }
            }
        case .media(let mediaRef, let seconds):
            let entry = try mediaEntry(mediaRef, label: "Media")
            guard let path = file(of: entry) else { throw ToolError("Could not resolve a URL for \(mediaRef).") }
            callback = RenderLookCallback(id: requestId, path: path, mediaType: entry.type.rawValue,
                                          sourceSeconds: entry.type == .image ? 0 : seconds,
                                          sourceWidth: entry.sourceWidth, sourceHeight: entry.sourceHeight, look: nil)
        }
        let reply: RenderLookReply = try host.call(callback)
        if let error = reply.error { throw ToolError("Could not render the frame: \(error)") }
        guard let jpeg = reply.jpeg, let pixels = reply.pixels.flatMap({ Data(base64Encoded: $0) }),
              let scopes = ColorScopes.measure(rgba: [UInt8](pixels)) else {
            throw ToolError("Could not measure the frame: the app returned no pixels.")
        }
        return (AgentImage(base64: jpeg, mediaType: "image/jpeg"), scopes)
    }

    private func mediaEntry(_ id: String, label: String) throws -> MediaManifestEntry {
        guard let entry = manifest.entries.first(where: { $0.id == id }) else { throw ToolError("\(label) not found: \(id)") }
        return entry
    }

    private func file(of entry: MediaManifestEntry) -> String? {
        guard let url = projectURL.flatMap({ entry.expectedURL(projectURL: $0) }),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url.path
    }
}
