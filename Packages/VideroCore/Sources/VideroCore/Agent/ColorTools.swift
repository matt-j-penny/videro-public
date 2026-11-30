import Foundation

/// apply_color, apply_effect, set_masks and inspect_color, shared by the Mac and Windows hosts.
public enum ColorTools {
    /// Copies a LUT into the app's storage and returns where it went; throws ToolError when the file is missing or invalid.
    public typealias LUTStorer = (String) throws -> String

    private static func visualClip(_ project: AgentProjectState, _ id: String, tool: String) throws -> Clip {
        guard let clip = project.timeline.clip(id: id) else { throw ToolError("Clip not found: \(id)") }
        guard clip.mediaType == .video || clip.mediaType == .image else {
            throw ToolError("Clip \(id) is a \(clip.mediaType.rawValue) clip; \(tool) needs a video or image clip.")
        }
        return clip
    }

    private static func mutating(_ timeline: Timeline, ids: Set<String>, _ modify: (inout Clip) -> Void) -> Timeline {
        var timeline = timeline
        for ti in timeline.tracks.indices {
            for ci in timeline.tracks[ti].clips.indices where ids.contains(timeline.tracks[ti].clips[ci].id) {
                modify(&timeline.tracks[ti].clips[ci])
            }
        }
        return timeline
    }

    // MARK: apply_color

    public static func applyColor(_ project: AgentProjectState, _ args: [String: Any], storeLUT: LUTStorer) throws -> AgentEdit {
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
        for id in input.clipIds { _ = try visualClip(project, id, tool: "apply_color") }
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
        let actionName = input.clipIds.count == 1 ? "Color Grade (Agent)" : "Color Grade ×\(input.clipIds.count) (Agent)"
        let timeline = mutating(project.timeline, ids: Set(input.clipIds)) { clip in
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
        return AgentEdit(actionName: actionName, timeline: timeline, touched: input.clipIds)
    }

    // MARK: apply_effect

    struct ApplyEffectInput: DecodableToolArgs {
        struct Entry: Decodable {
            let type: String
            let params: [String: Double]?
            let enabled: Bool?
        }
        let clipIds: [String]
        let effects: [Entry]?
        let remove: [String]?
        static let allowedKeys: Set<String> = ["clipIds", "effects", "remove"]
    }

    /// Registry-driven effect stack editing for non-color effects (apply_color owns color.*).
    public static func applyEffect(_ project: AgentProjectState, _ args: [String: Any]) throws -> AgentEdit {
        let input: ApplyEffectInput = try decodeToolArgs(args, path: "apply_effect")
        guard !input.clipIds.isEmpty else { throw ToolError("clipIds is empty.") }
        let adds = input.effects ?? []
        let removes = input.remove ?? []
        guard !adds.isEmpty || !removes.isEmpty else {
            throw ToolError("Provide effects to add/update or remove types to delete.")
        }
        for e in adds {
            guard let d = EffectCatalog.spec(id: e.type) else {
                throw ToolError("Unknown effect '\(e.type)'. See the apply_effect description for available types.")
            }
            guard !e.type.hasPrefix("color.") else {
                throw ToolError("'\(e.type)' is a color grade — use apply_color, not apply_effect.")
            }
            if let params = e.params {
                let allowed = Set(d.params.map(\.key))
                let unknown = Set(params.keys).subtracting(allowed)
                guard unknown.isEmpty else {
                    throw ToolError("\(e.type): unknown param(s) '\(unknown.sorted().joined(separator: "', '"))'. Allowed: \(allowed.sorted().joined(separator: ", ")).")
                }
            }
        }
        for id in input.clipIds { _ = try visualClip(project, id, tool: "apply_effect") }
        let clearsBlur = adds.contains { $0.type == Effect.gaussianBlurType && $0.params?[Effect.gaussianBlurRadiusKey] != nil }
        let clearedBlurIds = clearsBlur ? input.clipIds.filter { project.timeline.clip(id: $0)?.blurKeyframeTrack != nil } : []

        let actionName = input.clipIds.count == 1 ? "Apply Effect (Agent)" : "Apply Effect ×\(input.clipIds.count) (Agent)"
        let timeline = mutating(project.timeline, ids: Set(input.clipIds)) { clip in
            var stack = clip.effects ?? []
            for type in removes { stack.removeAll { $0.type == type } }
            for e in adds {
                guard let d = EffectCatalog.spec(id: e.type) else { continue }
                var effect = stack.first { $0.type == e.type } ?? d.makeEffect()
                if let enabled = e.enabled { effect.enabled = enabled }
                if let params = e.params {
                    for spec in d.params where params[spec.key] != nil {
                        let v = min(spec.range.upperBound, max(spec.range.lowerBound, params[spec.key]!))
                        effect.params[spec.key] = EffectParam(value: (v * 1000).rounded() / 1000)
                    }
                }
                stack.removeAll { $0.type == e.type }
                stack.insert(effect, at: Effect.insertIndex(stack, for: e.type))
            }
            clip.effects = stack.isEmpty ? nil : stack
        }
        let notes = clearedBlurIds.isEmpty ? [] : ["Static blur cleared existing blur keyframes on: \(clearedBlurIds.joined(separator: ", "))."]
        return AgentEdit(actionName: actionName, timeline: timeline, touched: input.clipIds, notes: notes)
    }

    // MARK: set_masks

    private static let maskAllowedKeys: Set<String> = [
        "shape", "name", "enabled", "centerX", "centerY", "width", "height", "rotation",
        "feather", "expansion", "inverted", "cutOut", "effects",
    ]

    /// Replaces a clip's masks with the given list; an empty list removes them all.
    public static func setMasks(_ project: AgentProjectState, _ args: [String: Any]) throws -> AgentEdit {
        try validateUnknownKeys(args, allowed: ["clipId", "masks"], path: "set_masks")
        let clipId = try args.requireString("clipId")
        _ = try visualClip(project, clipId, tool: "set_masks")
        guard let rows = args["masks"] as? [Any] else {
            throw ToolError("set_masks.masks: expected an array (empty to remove all masks)")
        }
        let masks = try rows.enumerated().map { try parseMask($1, path: "set_masks.masks[\($0)]") }
        let timeline = mutating(project.timeline, ids: [clipId]) { $0.masks = masks.isEmpty ? nil : masks }
        return AgentEdit(actionName: "Set Masks (Agent)", timeline: timeline, touched: [clipId], extra: ["masks": masks.count])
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
            guard isJSONBoolean(value), let bool = value as? Bool else { throw ToolError("\(path).\(key): expected true or false") }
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
                guard let type = effect.string("type"), let spec = EffectCatalog.spec(id: type) else {
                    throw ToolError("\(effectPath).type: unknown effect. Use an effect type from apply_effect or apply_color.")
                }
                var made = spec.makeEffect()
                if let params = effect["params"] {
                    guard let params = params as? [String: Any] else { throw ToolError("\(effectPath).params: expected an object") }
                    let allowed = Set(spec.params.map(\.key))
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

    // MARK: inspect_color

    struct InspectColorInput: DecodableToolArgs {
        let clipId: String?
        let mediaRef: String?
        let atFrame: Int?
        let reference: String?
        static let allowedKeys: Set<String> = ["clipId", "mediaRef", "atFrame", "reference"]
    }

    /// One frame inspect_color measures: a clip's graded look at a clip-relative frame, or a raw asset's midpoint.
    public enum InspectSubject: Sendable, Equatable {
        case clip(id: String, offset: Int, sourceFrame: Double)
        case media(id: String, seconds: Double)
    }

    public struct InspectColorPlan: Sendable, Equatable {
        public var subject: InspectSubject
        public var reference: InspectSubject?
    }

    /// Validates the request and decides which frames to measure; the host renders and measures them.
    public static func inspectColorPlan(_ project: AgentProjectState, _ args: [String: Any]) throws -> InspectColorPlan {
        let input: InspectColorInput = try decodeToolArgs(args, path: "inspect_color")
        let subject: InspectSubject
        if let clipId = input.clipId {
            let clip = try visualClip(project, clipId, tool: "inspect_color")
            _ = try visualMedia(project, clip.mediaRef, label: "Clip source")
            // trim/duration are timeline-fps frame counts, so source time uses timeline.fps too.
            if let f = input.atFrame {
                let offset = max(0, min(clip.durationFrames - 1, f - clip.startFrame))
                subject = .clip(id: clipId, offset: offset, sourceFrame: Double(clip.trimStartFrame) + Double(offset) * clip.speed)
            } else {
                subject = .clip(id: clipId, offset: clip.durationFrames / 2,
                                sourceFrame: Double(clip.trimStartFrame) + Double(clip.sourceFramesConsumed) / 2)
            }
        } else if let mediaRef = input.mediaRef {
            let media = try visualMedia(project, mediaRef, label: "Media")
            subject = .media(id: mediaRef, seconds: media.durationSeconds / 2)
        } else {
            throw ToolError("Provide either clipId (measures the graded clip) or mediaRef (measures the raw asset).")
        }
        var reference: InspectSubject?
        if let ref = input.reference {
            let media = try visualMedia(project, ref, label: "Reference")
            reference = .media(id: ref, seconds: media.durationSeconds / 2)
        }
        return InspectColorPlan(subject: subject, reference: reference)
    }

    private static func visualMedia(_ project: AgentProjectState, _ id: String, label: String) throws -> MediaInfo {
        guard let media = project.mediaInfo(for: id) else { throw ToolError("\(label) not found: \(id)") }
        guard media.type == .video || media.type == .image else {
            throw ToolError("\(label) \(id) is a \(media.type.rawValue) asset; inspect_color needs a video or image asset.")
        }
        return media
    }

    /// The JSON inspect_color returns after its images.
    public static func inspectColorReply(plan: InspectColorPlan, subject: Scopes, reference: Scopes?) throws -> String {
        let key: String = if case .clip = plan.subject { "clip" } else { "media" }
        var payload: [String: Any] = [key: ColorScopes.readout(subject)]
        if let reference {
            payload["reference"] = ColorScopes.readout(reference)
            payload["gap"] = ColorScopes.gap(current: subject, reference: reference)
        }
        guard let json = agentJSONString(payload) else { throw ToolError("Failed to encode scopes.") }
        return json
    }
}
