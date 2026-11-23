import Foundation

extension ToolExecutor {
    private static let maskAllowedKeys: Set<String> = [
        "shape", "name", "enabled", "centerX", "centerY", "width", "height", "rotation",
        "feather", "expansion", "inverted", "cutOut", "effects",
    ]

    /// Replaces a clip's masks with the given list; an empty list removes them all.
    func setMasks(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        try validateUnknownKeys(args, allowed: ["clipId", "masks"], path: "set_masks")
        let clipId = try args.requireString("clipId")
        guard let clip = editor.clipFor(id: clipId) else { throw ToolError("Clip not found: \(clipId)") }
        guard clip.mediaType == .video || clip.mediaType == .image else {
            throw ToolError("Clip \(clipId) is a \(clip.mediaType.rawValue) clip; set_masks needs a video or image clip.")
        }
        guard let rows = args["masks"] as? [Any] else {
            throw ToolError("set_masks.masks: expected an array (empty to remove all masks)")
        }
        let masks = try rows.enumerated().map { try Self.parseMask($1, path: "set_masks.masks[\($0)]") }

        let snapshot = timelineSnapshot(editor)
        editor.undo.perform("Set Masks (Agent)") {
            editor.mutateClips(ids: [clipId], actionName: "Set Masks (Agent)") { $0.masks = masks.isEmpty ? nil : masks }
        }
        return mutationResult(editor, since: snapshot, touched: [clipId], extra: ["masks": masks.count])
    }

    private static func parseMask(_ raw: Any, path: String) throws -> ClipMask {
        guard let entry = raw as? [String: Any] else { throw ToolError("\(path): expected an object") }
        try validateUnknownKeys(entry, allowed: maskAllowedKeys, path: path)
        guard let shape = entry.string("shape").flatMap(ClipMask.Shape.init(rawValue:)) else {
            throw ToolError("\(path).shape: expected \(ClipMask.Shape.allCases.map(\.rawValue).joined(separator: " or "))")
        }
        var mask = ClipMask(shape: shape, name: entry.string("name") ?? "")

        func number(_ key: String, _ range: ClosedRange<Double>, _ fallback: Double) throws -> Double {
            guard entry[key] != nil else { return fallback }
            guard let value = entry.double(key), value.isFinite, range.contains(value) else {
                throw ToolError("\(path).\(key): expected a number from \(range.lowerBound) through \(range.upperBound)")
            }
            return value
        }
        func flag(_ key: String, _ fallback: Bool) throws -> Bool {
            guard let value = entry[key] else { return fallback }
            guard let bool = value as? Bool else { throw ToolError("\(path).\(key): expected true or false") }
            return bool
        }

        mask.seed.geometry.centerX = try number("centerX", 0...1, 0.5)
        mask.seed.geometry.centerY = try number("centerY", 0...1, 0.5)
        mask.seed.geometry.width = try number("width", 0.01...2, 0.5)
        mask.seed.geometry.height = try number("height", 0.01...2, 0.5)
        mask.seed.geometry.rotation = try number("rotation", -360...360, 0)
        mask.feather = try number("feather", ClipMask.featherRange, 0)
        mask.expansion = try number("expansion", ClipMask.expansionRange, 0)
        mask.enabled = try flag("enabled", true)
        mask.inverted = try flag("inverted", false)
        mask.removesBackground = try flag("cutOut", false)

        if let rawEffects = entry["effects"] {
            guard let effects = rawEffects as? [Any] else { throw ToolError("\(path).effects: expected an array") }
            mask.effects = try effects.enumerated().map { index, rawEffect in
                let effectPath = "\(path).effects[\(index)]"
                guard let effect = rawEffect as? [String: Any] else { throw ToolError("\(effectPath): expected an object") }
                try validateUnknownKeys(effect, allowed: ["type", "params"], path: effectPath)
                guard let type = effect.string("type"), let descriptor = EffectRegistry.descriptor(id: type) else {
                    throw ToolError("\(effectPath).type: unknown effect. Use an effect type from apply_effect or apply_color.")
                }
                var made = descriptor.makeEffect()
                if let params = effect["params"] {
                    guard let params = params as? [String: Any] else { throw ToolError("\(effectPath).params: expected an object") }
                    let allowed = Set(descriptor.params.map(\.key))
                    for (key, value) in params {
                        guard allowed.contains(key) else {
                            throw ToolError("\(effectPath).params: unknown param '\(key)' for \(type). Valid: \(allowed.sorted().joined(separator: ", "))")
                        }
                        guard let number = params.double(key), number.isFinite else {
                            throw ToolError("\(effectPath).params.\(key): expected a number, got \(value)")
                        }
                        made.params[key] = EffectParam(value: number)
                    }
                }
                return made
            }
        }
        guard mask.removesBackground || !mask.effects.isEmpty else {
            throw ToolError("\(path): a mask needs effects to apply inside it, or cutOut: true. Otherwise it changes nothing.")
        }
        return mask
    }
}
