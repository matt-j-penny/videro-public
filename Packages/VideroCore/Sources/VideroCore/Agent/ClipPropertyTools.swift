import Foundation

struct SetClipPropertiesInput: DecodableToolArgs {
    let clipIds: [String]?
    let durationFrames: Int?
    let trimStartFrame: Int?
    let trimEndFrame: Int?
    let speed: Double?
    let volumeDb: Double?
    let opacity: Double?
    let fadeInFrames: Int?
    let fadeOutFrames: Int?
    let fadeInInterpolation: String?
    let fadeOutInterpolation: String?
    let edgeRounding: Double?
    let edgeSoftness: Double?
    let transform: ParsedTransform?
    let crop: ParsedCrop?
    let blendMode: String?

    static let allowedKeys: Set<String> = Set([
        "clipIds",
        "durationFrames", "trimStartFrame", "trimEndFrame", "speed",
        "volumeDb", "opacity",
        "fadeInFrames", "fadeOutFrames", "fadeInInterpolation", "fadeOutInterpolation",
        "edgeRounding", "edgeSoftness",
        "transform", "crop",
        "blendMode",
    ])

    var hasAnyProperty: Bool {
        durationFrames != nil || trimStartFrame != nil || trimEndFrame != nil
            || speed != nil || volumeDb != nil || opacity != nil
            || fadeInFrames != nil || fadeOutFrames != nil
            || fadeInInterpolation != nil || fadeOutInterpolation != nil
            || edgeRounding != nil || edgeSoftness != nil
            || transform?.hasAnyField == true
            || crop?.hasAnyField == true
            || blendMode != nil
    }
}

struct SetKeyframesInput: DecodableToolArgs {
    let clipId: String
    let property: String
    static let allowedKeys: Set<String> = ["clipId", "property", "keyframes"]
}

/// Partial transform for generic clip property updates.
struct ParsedTransform: Decodable {
    var centerX: Double?
    var centerY: Double?
    var width: Double?
    var height: Double?
    var rotation: Double?
    var flipHorizontal: Bool?
    var flipVertical: Bool?

    static let allowedKeys: Set<String> = [
        "centerX", "centerY", "width", "height", "rotation", "flipHorizontal", "flipVertical",
    ]

    var hasLayoutField: Bool {
        centerX != nil || centerY != nil || width != nil || height != nil
    }

    var hasAnyField: Bool {
        hasLayoutField || rotation != nil
            || flipHorizontal != nil || flipVertical != nil
    }

    func apply(to clip: inout Clip) {
        if let centerX { clip.transform.centerX = centerX }
        if let centerY { clip.transform.centerY = centerY }
        if let width { clip.transform.width = width }
        if let height { clip.transform.height = height }
        if let rotation { clip.transform.rotation = rotation; clip.rotationTrack = nil }
        if let flipHorizontal { clip.transform.flipHorizontal = flipHorizontal }
        if let flipVertical { clip.transform.flipVertical = flipVertical }
    }
}

/// Partial source crop for generic clip property updates. Insets are 0–1 of the source.
struct ParsedCrop: Decodable {
    var left: Double?
    var top: Double?
    var right: Double?
    var bottom: Double?

    static let allowedKeys: Set<String> = ["left", "top", "right", "bottom"]

    var hasAnyField: Bool {
        left != nil || top != nil || right != nil || bottom != nil
    }

    func merged(onto crop: Crop, path: String) throws -> Crop {
        func inset(_ value: Double?, name: String) throws -> Double? {
            guard let value else { return nil }
            guard value >= 0 else {
                throw ToolError("\(path).\(name) must be >= 0 (got \(value))")
            }
            return value
        }
        var out = crop
        if let left = try inset(left, name: "left") { out.left = left }
        if let top = try inset(top, name: "top") { out.top = top }
        if let right = try inset(right, name: "right") { out.right = right }
        if let bottom = try inset(bottom, name: "bottom") { out.bottom = bottom }
        guard out.visibleWidthFraction >= Crop.minimumVisibleFraction,
              out.visibleHeightFraction >= Crop.minimumVisibleFraction else {
            throw ToolError(
                "\(path) must leave at least \(Crop.minimumVisibleFraction) of the source visible on each axis "
                    + "(got width \(out.visibleWidthFraction), height \(out.visibleHeightFraction))"
            )
        }
        return out
    }
}

/// set_clip_properties and set_keyframes.
public enum ClipPropertyTools {
    // MARK: set_clip_properties

    public static func setClipProperties(_ project: AgentProjectState, _ args: [String: Any]) throws -> AgentEdit {
        var timeline = project.timeline
        if let rawTransform = args["transform"] {
            guard let transform = rawTransform as? [String: Any] else {
                throw ToolError("set_clip_properties.transform: expected object")
            }
            try validateUnknownKeys(
                transform,
                allowed: ParsedTransform.allowedKeys,
                path: "set_clip_properties.transform"
            )
        }
        if let rawCrop = args["crop"] {
            guard let crop = rawCrop as? [String: Any] else {
                throw ToolError("set_clip_properties.crop: expected object")
            }
            try validateUnknownKeys(
                crop,
                allowed: ParsedCrop.allowedKeys,
                path: "set_clip_properties.crop"
            )
        }
        let input: SetClipPropertiesInput = try decodeToolArgs(args, path: "set_clip_properties")
        let clipIds = input.clipIds ?? []
        guard !clipIds.isEmpty else { throw ToolError("Provide a non-empty 'clipIds' array") }
        guard input.hasAnyProperty else {
            throw ToolError("set_clip_properties needs at least one property to apply")
        }
        if let df = input.durationFrames, df < 1 {
            throw ToolError("durationFrames must be >= 1 (got \(df))")
        }
        if let s = input.speed, s <= 0 {
            throw ToolError("speed must be > 0 (got \(s))")
        }
        if let v = input.volumeDb, !(VolumeScale.floorDb...VolumeScale.ceilingDb).contains(v) {
            throw ToolError("volumeDb must be between \(VolumeScale.floorDb) and +\(VolumeScale.ceilingDb) dB (got \(v))")
        }
        if let o = input.opacity, !(0...1).contains(o) {
            throw ToolError("opacity must be between 0 and 1 (got \(o))")
        }
        if let frames = input.fadeInFrames, frames < 0 {
            throw ToolError("fadeInFrames must be >= 0 (got \(frames))")
        }
        if let frames = input.fadeOutFrames, frames < 0 {
            throw ToolError("fadeOutFrames must be >= 0 (got \(frames))")
        }
        let fadeInInterpolation = try Self.fadeInterpolation(
            input.fadeInInterpolation,
            field: "fadeInInterpolation"
        )
        let fadeOutInterpolation = try Self.fadeInterpolation(
            input.fadeOutInterpolation,
            field: "fadeOutInterpolation"
        )
        for (name, value) in [
            ("edgeRounding", input.edgeRounding),
            ("edgeSoftness", input.edgeSoftness),
        ] {
            guard let value else { continue }
            guard value.isFinite, (0...1).contains(value) else {
                throw ToolError("\(name) must be between 0 and 1 (got \(value))")
            }
        }
        if let t = input.trimStartFrame, t < 0 {
            throw ToolError("trimStartFrame must be >= 0 (got \(t))")
        }
        if let t = input.trimEndFrame, t < 0 {
            throw ToolError("trimEndFrame must be >= 0 (got \(t))")
        }

        // Resolve clipIds + collect clips for validation.
        var targetClips: [String: Clip] = [:]
        for id in clipIds {
            guard let loc = timeline.location(ofClip: id) else { throw ToolError("Clip not found: \(id)") }
            targetClips[id] = timeline.tracks[loc.trackIndex].clips[loc.clipIndex]
        }

        if clipIds.contains(where: { timeline.clip(id: $0)?.multicamGroupId != nil }),
           input.trimStartFrame != nil || input.trimEndFrame != nil || input.durationFrames != nil || input.speed != nil {
            throw ToolError("Timing fields would slip a multicam clip out of sync — switch angles with change_cam; split/delete and property fields (volumeDb, opacity, edgeRounding, edgeSoftness, transform, crop) stay editable.")
        }

        if input.fadeInFrames != nil || input.fadeOutFrames != nil {
            for id in clipIds {
                guard var candidate = targetClips[id] else { continue }
                _ = Self.applyTimingChanges(
                    durationFrames: input.durationFrames,
                    trimStartFrame: input.trimStartFrame,
                    trimEndFrame: input.trimEndFrame,
                    speed: input.speed,
                    to: &candidate
                )
                let fadeInFrames = input.fadeInFrames ?? candidate.fadeInFrames
                let fadeOutFrames = input.fadeOutFrames ?? candidate.fadeOutFrames
                guard fadeInFrames <= candidate.durationFrames,
                      fadeOutFrames <= candidate.durationFrames - fadeInFrames else {
                    throw ToolError(
                        "Fades for clip \(id) must fit within its resulting duration of \(candidate.durationFrames) frames "
                            + "(fadeInFrames \(fadeInFrames) + fadeOutFrames \(fadeOutFrames))"
                    )
                }
            }
        }

        // blendMode applies only to visual (video/image) clips. "normal" clears it.
        var blendMode: BlendMode?
        let setBlendMode = input.blendMode != nil
        if let raw = input.blendMode {
            let nonVisual = targetClips.filter {
                $0.value.mediaType == .text || $0.value.mediaType == .audio
            }.map(\.key).sorted()
            if !nonVisual.isEmpty {
                throw ToolError("blendMode only applies to video/image clips: \(nonVisual.joined(separator: ", "))")
            }
            if raw != "normal" {
                guard let m = BlendMode(rawValue: raw) else {
                    throw ToolError("invalid blendMode '\(raw)'. Valid: \(BlendMode.allCases.map(\.rawValue).joined(separator: ", "))")
                }
                blendMode = m
            }
        }
        if input.edgeRounding != nil || input.edgeSoftness != nil {
            let unsupported = targetClips.filter {
                $0.value.mediaType == .audio || $0.value.mediaType == .text
            }.map(\.key).sorted()
            if !unsupported.isEmpty {
                throw ToolError("edgeRounding and edgeSoftness only apply to non-text visual clips: \(unsupported.joined(separator: ", "))")
            }
        }
        var crops: [String: Crop] = [:]
        if let parsedCrop = input.crop, parsedCrop.hasAnyField {
            let unsupported = targetClips.filter {
                $0.value.mediaType == .audio || $0.value.mediaType == .text
            }.map(\.key).sorted()
            if !unsupported.isEmpty {
                throw ToolError("crop only applies to non-text visual clips: \(unsupported.joined(separator: ", "))")
            }
            for id in clipIds {
                guard let clip = targetClips[id] else { continue }
                crops[id] = try parsedCrop.merged(
                    onto: clip.cropAt(frame: project.currentFrame),
                    path: "set_clip_properties.crop"
                )
            }
        }

        // Expand timing fields to linked partners via the shared model helper.
        // Partners drop trim/speed when they're text — handled per-partner below.
        let propagatesTiming = input.durationFrames != nil || input.trimStartFrame != nil
            || input.trimEndFrame != nil || input.speed != nil
        let partners: Set<String> = propagatesTiming
            ? timeline.timingPropagationPartners(of: Set(clipIds))
            : []

        var notes: [String] = []
        let clearedKeyframes = clipIds.filter { id in
            guard let loc = timeline.location(ofClip: id) else { return false }
            let clip = timeline.tracks[loc.trackIndex].clips[loc.clipIndex]
            return (input.volumeDb != nil && clip.volumeTrack != nil)
                || (input.opacity != nil && clip.opacityTrack != nil)
                || (input.transform?.rotation != nil && clip.rotationTrack != nil)
                || (input.crop?.hasAnyField == true && clip.cropTrack != nil)
        }
        if !clearedKeyframes.isEmpty {
            notes.append("Setting a static value cleared existing keyframes on: \(clearedKeyframes.joined(separator: ", ")).")
        }

        var beforeClips: [String: Clip] = [:]
        for id in clipIds + Array(partners) {
            beforeClips[id] = timeline.clip(id: id)
        }

        let setActionName = clipIds.count == 1 ? "Set Clip Property (Agent)" : "Set Clip Properties (Agent)"
        do {
            for id in clipIds {
                let changed = Self.applyPropertyChanges(
                    durationFrames: input.durationFrames,
                    trimStartFrame: input.trimStartFrame,
                    trimEndFrame: input.trimEndFrame,
                    speed: input.speed,
                    volumeDb: input.volumeDb,
                    opacity: input.opacity,
                    fadeInFrames: input.fadeInFrames,
                    fadeOutFrames: input.fadeOutFrames,
                    fadeInInterpolation: fadeInInterpolation,
                    fadeOutInterpolation: fadeOutInterpolation,
                    edgeRounding: input.edgeRounding,
                    edgeSoftness: input.edgeSoftness,
                    transform: input.transform,
                    crop: crops[id],
                    blendMode: blendMode,
                    setBlendMode: setBlendMode,
                    clipId: id,
                    timeline: &timeline
                )
                notes.append(contentsOf: changed.filter { $0.contains("skipped") }.map { "\(id): \($0)" })
            }
            for partnerId in partners {
                guard let pLoc = timeline.location(ofClip: partnerId) else { continue }
                let partnerIsText = timeline.tracks[pLoc.trackIndex].clips[pLoc.clipIndex].mediaType == .text
                _ = Self.applyPropertyChanges(
                    durationFrames: input.durationFrames,
                    trimStartFrame: partnerIsText ? nil : input.trimStartFrame,
                    trimEndFrame:   partnerIsText ? nil : input.trimEndFrame,
                    speed:          partnerIsText ? nil : input.speed,
                    volumeDb: nil, opacity: nil,
                    fadeInFrames: nil, fadeOutFrames: nil,
                    fadeInInterpolation: nil, fadeOutInterpolation: nil,
                    edgeRounding: nil, edgeSoftness: nil, transform: nil, crop: nil,
                    blendMode: nil, setBlendMode: false,
                    clipId: partnerId,
                    timeline: &timeline
                )
            }
        }
        let changed = beforeClips.contains { id, clip in timeline.clip(id: id) != clip }
        return AgentEdit(
            actionName: setActionName,
            timeline: timeline,
            touched: clipIds + Array(partners),
            extra: ["changed": changed],
            notes: notes
        )
    }

    static func applyPropertyChanges(
        durationFrames: Int?,
        trimStartFrame: Int?,
        trimEndFrame: Int?,
        speed: Double?,
        volumeDb: Double?,
        opacity: Double?,
        fadeInFrames: Int?,
        fadeOutFrames: Int?,
        fadeInInterpolation: Interpolation?,
        fadeOutInterpolation: Interpolation?,
        edgeRounding: Double?,
        edgeSoftness: Double?,
        transform: ParsedTransform?,
        crop: Crop?,
        blendMode: BlendMode?,
        setBlendMode: Bool,
        clipId: String,
        timeline: inout Timeline
    ) -> [String] {
        var changed: [String] = []
        timeline.modifyClip(id: clipId) { clip in
            changed.append(contentsOf: applyTimingChanges(
                durationFrames: durationFrames,
                trimStartFrame: trimStartFrame,
                trimEndFrame: trimEndFrame,
                speed: speed,
                to: &clip
            ))
            // Setting a scalar clears any existing keyframe track on the same property.
            if let v = volumeDb {
                clip.volume = VolumeScale.linearFromDb(v)
                clip.volumeTrack = nil
                changed.append("volumeDb")
            }
            if let v = opacity        { clip.opacity = v; clip.opacityTrack = nil; changed.append("opacity") }
            if let v = fadeInFrames   { clip.setFade(.left, frames: v); changed.append("fadeInFrames") }
            if let v = fadeOutFrames  { clip.setFade(.right, frames: v); changed.append("fadeOutFrames") }
            if let v = fadeInInterpolation {
                clip.setFadeInterpolation(.left, v)
                changed.append("fadeInInterpolation")
            }
            if let v = fadeOutInterpolation {
                clip.setFadeInterpolation(.right, v)
                changed.append("fadeOutInterpolation")
            }
            if let v = edgeRounding { clip.edgeRounding = v; changed.append("edgeRounding") }
            if let v = edgeSoftness { clip.edgeSoftness = v; changed.append("edgeSoftness") }
            if setBlendMode           { clip.blendMode = blendMode; changed.append("blendMode") }
            if let t = transform {
                t.apply(to: &clip)
                changed.append("transform")
            }
            if let crop {
                clip.crop = crop
                clip.cropTrack = nil
                changed.append("crop")
            }
        }
        return changed
    }

    private static func applyTimingChanges(
        durationFrames: Int?,
        trimStartFrame: Int?,
        trimEndFrame: Int?,
        speed: Double?,
        to clip: inout Clip
    ) -> [String] {
        var changed: [String] = []
        if let v = durationFrames {
            clip.setDuration(v)
            changed.append("durationFrames")
        }
        if let v = trimStartFrame { clip.trimStartFrame = v; changed.append("trimStartFrame") }
        if let v = trimEndFrame   { clip.trimEndFrame   = v; changed.append("trimEndFrame") }
        if let v = speed {
            if !clip.supportsRetiming {
                changed.append("speed skipped (nested timelines don't support retiming)")
            } else {
                if durationFrames == nil, v > 0 {
                    let sourceConsumed = Double(clip.durationFrames) * clip.speed
                    clip.setDuration(max(1, safeInt((sourceConsumed / v).rounded()) ?? clip.durationFrames))
                    changed.append("durationFrames")
                }
                clip.speed = v
                changed.append("speed")
            }
        }
        return changed
    }

    private static func fadeInterpolation(_ rawValue: String?, field: String) throws -> Interpolation? {
        guard let rawValue else { return nil }
        guard let value = Interpolation(rawValue: rawValue), value == .linear || value == .smooth else {
            throw ToolError("\(field) must be 'linear' or 'smooth' (got '\(rawValue)')")
        }
        return value
    }

    // MARK: set_keyframes

    private static let keyframePropertyNames: Set<String> = [
        "volumeDb", "opacity", "rotation", "position", "scale", "crop", "blur",
    ]

    public static func setKeyframes(_ project: AgentProjectState, _ args: [String: Any]) throws -> AgentEdit {
        var timeline = project.timeline
        let input: SetKeyframesInput = try decodeToolArgs(args, path: "set_keyframes")
        guard let rows = args["keyframes"] as? [Any] else {
            throw ToolError("Missing required field 'keyframes' (must be an array)")
        }
        guard Self.keyframePropertyNames.contains(input.property) else {
            throw ToolError("Unknown property '\(input.property)'. Expected one of: \(Self.keyframePropertyNames.sorted().joined(separator: ", "))")
        }
        guard let targetClip = timeline.clip(id: input.clipId) else {
            throw ToolError("Clip not found: \(input.clipId)")
        }
        if input.property == "blur", !targetClip.supportsKeyframes(for: .blur) {
            throw ToolError("Clip \(input.clipId) does not support blur keyframes.")
        }

        let applyKeyframes: (inout Clip) -> Void
        switch input.property {
        case "volumeDb":
            let kfs = try Self.parseScalarKeyframes(
                rows,
                path: "keyframes",
                valueName: "decibels",
                range: VolumeScale.floorDb...VolumeScale.ceilingDb
            )
            applyKeyframes = { $0.volumeTrack = kfs.keyframes.isEmpty ? nil : kfs }
        case "opacity":
            let kfs = try Self.parseScalarKeyframes(rows, path: "keyframes", range: 0...1)
            applyKeyframes = { $0.opacityTrack = kfs.keyframes.isEmpty ? nil : kfs }
        case "rotation":
            let kfs = try Self.parseScalarKeyframes(rows, path: "keyframes")
            applyKeyframes = { $0.rotationTrack = kfs.keyframes.isEmpty ? nil : kfs }
        case "position":
            let kfs = try Self.parsePairKeyframes(rows, path: "keyframes")
            applyKeyframes = { $0.positionTrack = kfs.keyframes.isEmpty ? nil : kfs }
        case "scale":
            let kfs = try Self.parsePairKeyframes(rows, path: "keyframes")
            applyKeyframes = { $0.scaleTrack = kfs.keyframes.isEmpty ? nil : kfs }
        case "crop":
            let kfs = try Self.parseCropKeyframes(rows, path: "keyframes")
            applyKeyframes = { $0.cropTrack = kfs.keyframes.isEmpty ? nil : kfs }
        case "blur":
            let kfs = try Self.parseScalarKeyframes(rows, path: "keyframes", range: 0...100)
            applyKeyframes = { $0.setBlurKeyframeTrack(kfs) }
        default:
            throw ToolError("Unknown property '\(input.property)'")
        }

        timeline.modifyClip(id: input.clipId, applyKeyframes)

        let notes = rows.isEmpty ? ["Cleared \(input.property) keyframes."] : []
        return AgentEdit(actionName: "Set Keyframes (Agent)", timeline: timeline, touched: [input.clipId], notes: notes)
    }

    // MARK: - Keyframe row parsing (shared by set_keyframes)

    /// Parse `[[frame, value0, value1, ..., interp?], ...]` into a keyframe track.
    private static func parseKeyframes<V>(
        _ rows: [Any],
        path: String,
        fieldNames: [String],
        validateValues: (Int, [Double]) throws -> Void = { _, _ in },
        build: ([Double]) -> V
    ) throws -> KeyframeTrack<V> {
        let arity = fieldNames.count
        let labels = fieldNames.joined(separator: ", ")
        let minLen = arity + 1
        let maxLen = arity + 2

        var out: [Keyframe<V>] = []
        for (i, raw) in rows.enumerated() {
            guard let row = raw as? [Any] else {
                throw ToolError("\(path)[\(i)]: expected array [frame, \(labels), interp?]")
            }
            guard row.count == minLen || row.count == maxLen else {
                throw ToolError("\(path)[\(i)]: expected [frame, \(labels)] or [frame, \(labels), interp] (got \(row.count) elements)")
            }
            let frame = try kfInt(row[0], at: "\(path)[\(i)][0] (frame)")
            let values = try (0..<arity).map { k in
                try kfDouble(row[k + 1], at: "\(path)[\(i)][\(k + 1)] (\(fieldNames[k]))")
            }
            try validateValues(i, values)
            let interp = try kfInterp(row.count > minLen ? row[minLen] : nil, at: "\(path)[\(i)][\(minLen)] (interp)")
            out.append(Keyframe(frame: frame, value: build(values), interpolationOut: interp))
        }
        return KeyframeTrack(keyframes: sortAndDedupe(out))
    }

    static func parseScalarKeyframes(
        _ rows: [Any],
        path: String,
        valueName: String = "value",
        range: ClosedRange<Double>? = nil
    ) throws -> KeyframeTrack<Double> {
        try parseKeyframes(
            rows,
            path: path,
            fieldNames: [valueName],
            validateValues: { index, values in
                guard let range, !range.contains(values[0]) else { return }
                throw ToolError(
                    "\(path)[\(index)][1] (\(valueName)): must be between \(range.lowerBound) and \(range.upperBound) (got \(values[0]))"
                )
            }
        ) {
            $0[0]
        }
    }

    static func parsePairKeyframes(_ rows: [Any], path: String) throws -> KeyframeTrack<AnimPair> {
        try parseKeyframes(rows, path: path, fieldNames: ["a", "b"]) { AnimPair(a: $0[0], b: $0[1]) }
    }

    static func parseCropKeyframes(_ rows: [Any], path: String) throws -> KeyframeTrack<Crop> {
        try parseKeyframes(rows, path: path, fieldNames: ["top", "right", "bottom", "left"]) {
            Crop(left: $0[3], top: $0[0], right: $0[1], bottom: $0[2])
        }
    }

    private static func sortAndDedupe<V>(_ kfs: [Keyframe<V>]) -> [Keyframe<V>] {
        let sorted = kfs.sorted { $0.frame < $1.frame }
        var out: [Keyframe<V>] = []
        out.reserveCapacity(sorted.count)
        for kf in sorted {
            if out.last?.frame == kf.frame { out[out.count - 1] = kf } else { out.append(kf) }
        }
        return out
    }

    private static func kfInt(_ raw: Any, at path: String) throws -> Int {
        guard !isJSONBoolean(raw) else { throw ToolError("\(path): expected integer") }
        if let v = raw as? Int { return v }
        if let v = raw as? Double, let i = safeInt(v) { return i }
        if let v = raw as? NSNumber, let i = safeInt(v.doubleValue) { return i }
        throw ToolError("\(path): expected integer")
    }

    private static func kfDouble(_ raw: Any, at path: String) throws -> Double {
        guard !isJSONBoolean(raw) else { throw ToolError("\(path): expected number") }
        let v: Double
        if let d = raw as? Double { v = d }
        else if let i = raw as? Int { v = Double(i) }
        else if let n = raw as? NSNumber { v = n.doubleValue }
        else { throw ToolError("\(path): expected number") }
        guard v.isFinite else {
            throw ToolError("\(path): value must be finite (got \(v))")
        }
        return v
    }

    private static func kfInterp(_ raw: Any?, at path: String) throws -> Interpolation {
        guard let raw else { return .smooth }
        guard let s = raw as? String, let i = Interpolation(rawValue: s) else {
            throw ToolError("\(path): expected one of 'linear', 'hold', 'smooth' (got \(raw))")
        }
        return i
    }

}
