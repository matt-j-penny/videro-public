import Foundation

/// add_shapes and update_shapes.
public enum ShapeTools {
    private static let addShapesAllowedKeys: Set<String> = [
        "kind", "trackIndex", "startFrame", "endFrame",
        "x", "y", "width", "height", "rotation",
        "from", "to", "thickness",
        "fill", "stroke", "strokeWidth", "cornerRadius", "opacity",
    ]

    private static let updateShapesAllowedKeys: Set<String> = [
        "clipIds", "kind", "fill", "stroke", "strokeWidth", "cornerRadius",
    ]

    private static let boxOnlyKeys = ["x", "y", "width", "height", "rotation", "stroke", "strokeWidth"]
    private static let lineOnlyKeys = ["from", "to", "thickness"]
    private static let positionRange = -1.0...2.0
    private static let sizeRange = 0.0...4.0
    private static let rotationRange = -3600.0...3600.0
    private static let defaultStrokeWidth = 4.0
    private static let defaultLineThickness = 8.0
    private static let noColor = "none"

    private struct PartialShapeSpec {
        let trackIndex: Int?
        let startFrame: Int
        let durationFrames: Int
        let shape: ClipShape
        let transform: Transform
        let opacity: Double
    }

    public static func addShapes(_ project: AgentProjectState, _ args: [String: Any]) throws -> AgentEdit {
        let timeline = project.timeline
        guard let rawEntries = args["entries"] as? [Any], !rawEntries.isEmpty else {
            throw ToolError("Missing or empty 'entries' array")
        }
        let canvas = (width: Double(timeline.width), height: Double(timeline.height))
        var partials: [PartialShapeSpec] = []
        partials.reserveCapacity(rawEntries.count)

        for (index, raw) in rawEntries.enumerated() {
            let path = "entries[\(index)]"
            guard let entry = raw as? [String: Any] else { throw ToolError("\(path) must be an object") }
            try validateUnknownKeys(entry, allowed: addShapesAllowedKeys, path: path)

            let kind = try requireKind(entry["kind"], path: path)
            let trackIndex = try optionalInt(entry, "trackIndex", path: path)
            guard let startFrame = exactJSONInt(entry["startFrame"]), let endFrame = exactJSONInt(entry["endFrame"]) else {
                throw ToolError("\(path): startFrame and endFrame are required integers")
            }
            if let trackIndex {
                guard timeline.tracks.indices.contains(trackIndex) else {
                    throw ToolError("\(path): track index \(trackIndex) out of range (0..\(timeline.tracks.count - 1))")
                }
                guard ClipType.shape.isCompatible(with: timeline.tracks[trackIndex].type) else {
                    throw ToolError("\(path): track \(trackIndex) is an audio track; shapes need a video track")
                }
            }
            guard startFrame >= 0 else { throw ToolError("\(path): startFrame must be >= 0 (got \(startFrame))") }
            guard endFrame > startFrame else {
                throw ToolError("\(path): endFrame (\(endFrame)) must be greater than startFrame (\(startFrame))")
            }

            let unsupported = (kind == .line ? boxOnlyKeys : lineOnlyKeys).filter { entry[$0] != nil }
            guard unsupported.isEmpty else {
                let hint = kind == .line
                    ? "a line takes from, to and thickness"
                    : "a \(kind.rawValue) takes x, y, width, height and rotation"
                throw ToolError("\(path): '\(unsupported.joined(separator: "', '"))' does not apply to kind '\(kind.rawValue)'; \(hint)")
            }

            var shape = ClipShape(kind: kind)
            try applyStyle(entry, to: &shape, path: path)
            guard shape.isVisible else {
                throw ToolError("\(path): fill is 'none' and there is no stroke, so nothing would be drawn")
            }
            let opacity = try number(entry, "opacity", in: 0...1, path: path) ?? 1
            let transform = kind == .line
                ? try lineTransform(entry, canvas: canvas, path: path)
                : try boxTransform(entry, kind: kind, canvas: canvas, path: path)

            partials.append(PartialShapeSpec(
                trackIndex: trackIndex, startFrame: startFrame, durationFrames: endFrame - startFrame,
                shape: shape, transform: transform, opacity: opacity
            ))
        }

        let omittedCount = partials.filter { $0.trackIndex == nil }.count
        guard omittedCount == 0 || omittedCount == partials.count else {
            throw ToolError("Mixed trackIndex: \(omittedCount) of \(partials.count) entries omitted trackIndex. Either set it on every entry or omit it on every entry (to stack the shapes on new top tracks).")
        }
        let specs = partials.map {
            ShapeClipSpec(
                trackIndex: $0.trackIndex ?? 0, startFrame: $0.startFrame, durationFrames: $0.durationFrames,
                shape: $0.shape, transform: $0.transform, opacity: $0.opacity
            )
        }

        var next = timeline
        let ids: [String]
        if omittedCount == 0 {
            for (index, spec) in specs.enumerated() {
                if let clash = specs[..<index].firstIndex(where: { $0.trackIndex == spec.trackIndex && $0.frames.overlaps(spec.frames) }) {
                    throw ToolError("entries[\(index)] and entries[\(clash)] overlap on track \(spec.trackIndex); a track holds one clip at a time. Put them on different tracks, or omit trackIndex on every entry to stack them automatically.")
                }
            }
            ids = next.placeShapeClips(specs)
        } else {
            ids = next.placeShapeClipsOnNewTracks(specs)
        }
        guard ids.count == specs.count else { throw ToolError("Failed to place the shapes") }
        return AgentEdit(actionName: specs.count == 1 ? "Add Shape (Agent)" : "Add Shapes (Agent)", timeline: next)
    }

    public static func updateShapes(_ project: AgentProjectState, _ args: [String: Any]) throws -> AgentEdit {
        let path = "update_shapes"
        try validateUnknownKeys(args, allowed: updateShapesAllowedKeys, path: path)
        var timeline = project.timeline
        guard let rawIds = args["clipIds"] as? [Any], !rawIds.isEmpty else {
            throw ToolError("\(path): provide a non-empty 'clipIds' array")
        }
        let clipIds = rawIds.compactMap { $0 as? String }
        guard clipIds.count == rawIds.count else { throw ToolError("\(path).clipIds: expected strings") }
        guard args.keys.contains(where: { $0 != "clipIds" }) else {
            throw ToolError("\(path) needs at least one of kind, fill, stroke, strokeWidth or cornerRadius")
        }
        let kind = try args["kind"].map { try requireKind($0, path: path) }

        var updated: [(ClipLocation, Clip)] = []
        for id in clipIds {
            guard let location = timeline.location(ofClip: id) else { throw ToolError("Clip not found: \(id)") }
            var clip = timeline.tracks[location.trackIndex].clips[location.clipIndex]
            guard clip.mediaType == .shape, var shape = clip.shape else {
                throw ToolError("Clip \(id) is not a shape. update_shapes restyles shapes; use update_text for text and set_clip_properties for other clips.")
            }
            if let kind { shape.setKind(kind) }
            try applyStyle(args, to: &shape, path: path)
            guard shape.isVisible else {
                throw ToolError("\(path): clip \(id) would have no fill and no stroke, so nothing would be drawn")
            }
            clip.shape = shape
            updated.append((location, clip))
        }
        for (location, clip) in updated {
            timeline.tracks[location.trackIndex].clips[location.clipIndex] = clip
        }
        return AgentEdit(
            actionName: clipIds.count == 1 ? "Update Shape (Agent)" : "Update Shapes (Agent)",
            timeline: timeline, touched: clipIds
        )
    }

    private static func applyStyle(_ entry: [String: Any], to shape: inout ClipShape, path: String) throws {
        if entry["fill"] != nil {
            shape.fillColor = try color(entry, "fill", path: path)
        }
        if entry["stroke"] != nil {
            guard shape.kind != .line else {
                throw ToolError("\(path): a line has no stroke; set its colour with fill and its weight with thickness")
            }
            shape.strokeColor = try color(entry, "stroke", path: path)
            if shape.strokeColor == nil {
                shape.strokeWidth = 0
            } else if shape.strokeWidth <= 0 {
                shape.strokeWidth = defaultStrokeWidth
            }
        }
        if let width = try number(entry, "strokeWidth", in: 0...ClipShape.maxStrokeWidth, path: path) {
            guard shape.strokeColor != nil, width > 0 else {
                throw ToolError("\(path): strokeWidth must be above 0 and needs a stroke colour; pass stroke 'none' to remove a stroke")
            }
            shape.strokeWidth = width
        }
        if let radius = try number(entry, "cornerRadius", in: 0...1, path: path) {
            guard shape.kind != .ellipse else {
                throw ToolError("\(path): cornerRadius does not apply to an ellipse")
            }
            shape.cornerRadius = radius
        }
    }

    private static func boxTransform(
        _ entry: [String: Any], kind: ClipShape.Kind, canvas: (width: Double, height: Double), path: String
    ) throws -> Transform {
        var transform = ClipShape.defaultTransform(kind: kind, canvasWidth: canvas.width, canvasHeight: canvas.height)
        let width = try number(entry, "width", in: sizeRange, path: path)
        let height = try number(entry, "height", in: sizeRange, path: path)
        for (key, value) in [("width", width), ("height", height)] where value == 0 {
            throw ToolError("\(path).\(key): must be above 0")
        }
        switch (width, height) {
        case (let width?, let height?):
            transform.width = width
            transform.height = height
        case (let width?, nil):
            transform.width = width
            transform.height = width * canvas.width / canvas.height
        case (nil, let height?):
            transform.height = height
            transform.width = height * canvas.height / canvas.width
        case (nil, nil):
            break
        }
        if let x = try number(entry, "x", in: positionRange, path: path) { transform.centerX = x }
        if let y = try number(entry, "y", in: positionRange, path: path) { transform.centerY = y }
        if let rotation = try number(entry, "rotation", in: rotationRange, path: path) { transform.rotation = rotation }
        return transform
    }

    private static func lineTransform(
        _ entry: [String: Any], canvas: (width: Double, height: Double), path: String
    ) throws -> Transform {
        let from = try point(entry, "from", path: path)
        let to = try point(entry, "to", path: path)
        let thickness = try number(entry, "thickness", in: 0...TextLayout.referenceCanvasHeight, path: path) ?? defaultLineThickness
        guard thickness > 0 else { throw ToolError("\(path).thickness: must be above 0") }
        guard let transform = ClipShape.lineTransform(
            from: from, to: to, thickness: thickness, canvasWidth: canvas.width, canvasHeight: canvas.height
        ) else {
            throw ToolError("\(path): from and to are the same point, so the line has no length")
        }
        return transform
    }

    private static func point(_ entry: [String: Any], _ key: String, path: String) throws -> (x: Double, y: Double) {
        guard let raw = entry[key] as? [Any], raw.count == 2,
              let x = strictNumber(raw[0]), let y = strictNumber(raw[1]) else {
            throw ToolError("\(path).\(key): a line needs [x, y] in 0–1 canvas coordinates")
        }
        guard positionRange.contains(x), positionRange.contains(y) else {
            throw ToolError("\(path).\(key): coordinates must be within \(positionRange.lowerBound)…\(positionRange.upperBound) (0–1 is the canvas)")
        }
        return (x, y)
    }

    private static func requireKind(_ raw: Any?, path: String) throws -> ClipShape.Kind {
        guard let kind = (raw as? String).flatMap(ClipShape.Kind.init(rawValue:)) else {
            throw ToolError("\(path).kind: expected one of \(ClipShape.Kind.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        return kind
    }

    /// nil for 'none'.
    private static func color(_ entry: [String: Any], _ key: String, path: String) throws -> TextStyle.RGBA? {
        guard let raw = entry[key] as? String else {
            throw ToolError("\(path).\(key): expected a hex colour or '\(noColor)'")
        }
        if raw == noColor { return nil }
        return try parseColorHex(raw, path: "\(path).\(key)")
    }

    private static func optionalInt(_ entry: [String: Any], _ key: String, path: String) throws -> Int? {
        guard let raw = entry[key] else { return nil }
        guard let value = exactJSONInt(raw) else { throw ToolError("\(path).\(key): expected an integer") }
        return value
    }

    private static func number(
        _ entry: [String: Any], _ key: String, in range: ClosedRange<Double>, path: String
    ) throws -> Double? {
        guard let raw = entry[key] else { return nil }
        guard let value = strictNumber(raw) else { throw ToolError("\(path).\(key): expected a finite number") }
        guard range.contains(value) else {
            throw ToolError("\(path).\(key): \(value) is outside \(range.lowerBound)…\(range.upperBound)")
        }
        return value
    }

    private static func strictNumber(_ raw: Any) -> Double? {
        guard !isJSONBoolean(raw), let value = (raw as? NSNumber)?.doubleValue, value.isFinite else { return nil }
        return value
    }
}
