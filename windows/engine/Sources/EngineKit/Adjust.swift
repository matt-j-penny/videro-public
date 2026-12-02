import Foundation
import VideroCore

/// One Adjust inspector edit, applied to every selected clip with VideroCore's writers.
public struct LookChange: Decodable, Sendable {
    public enum Kind: String, Decodable, Sendable {
        case param, params, curve, hueCurve, lut, lutIntensity, reset, sectionEnabled, invert
        case blendMode, edgeRounding, edgeSoftness, cropInset, resetCrop
        case addMask, removeMask, updateMask, addMaskEffect, removeMaskEffect, maskEffectEnabled, maskEffectParam
    }

    public var kind: Kind
    public var actionName: String
    public var effectId: String?
    public var key: String?
    public var value: Double?
    public var values: [String: Double]?
    public var channel: String?
    public var points: [CurvePoint]?
    public var path: String?
    public var effectIds: [String]?
    public var enabled: Bool?
    public var blendMode: BlendMode?
    public var edge: String?
    public var maskId: String?
    public var maskEffectId: String?
    public var shape: ClipMask.Shape?
}

/// A clip's look as the Adjust inspector shows it.
public struct ClipLookState: Encodable, Sendable {
    public var clipId: String
    public var mediaType: String
    public var effects: [Effect]
    public var masks: [ClipMask]
    public var crop: Crop
    public var cropAnimated: Bool
    public var blendMode: BlendMode
    public var edgeRounding: Double
    public var edgeSoftness: Double
}

public struct AdjustSectionReply: Encodable, Sendable {
    public var hasEffects: Bool
    public var isEnabled: Bool
}

public struct EffectSpecReply: Encodable, Sendable {
    public struct Param: Encodable, Sendable {
        public var key: String
        public var label: String
        public var min: Double
        public var max: Double
        public var defaultValue: Double
        public var unit: String
    }
    public var id: String
    public var displayName: String
    public var params: [Param]
}

public struct AdjustReply: Encodable, Sendable {
    public var looks: [ClipLookState]?
    /// Section state by the effect ids the inspector passed for each section.
    public var sections: [String: AdjustSectionReply]?
    public var basicSubgroups: [AdjustSubgroup]?
    public var effectsSubgroups: [AdjustSubgroup]?
    public var effects: [EffectSpecReply]?
    public var maskEffectIds: [String]?
    public var curveTableWidth: Int?
    /// lut: the cube's edge and its RGBA float32 little-endian data, base64.
    public var lutDimension: Int?
    public var lutData: String?
    public var maskId: String?
}

extension AdjustReply {
    init(_ lut: CubeLUT) {
        lutDimension = lut.dimension
        lutData = lut.rgba.withUnsafeBufferPointer { Data(buffer: $0) }.base64EncodedString()
    }
}

/// A live (uncommitted) look for a clip while a slider drags; ignored once the committed clip changes.
struct LiveLook {
    var base: Clip
    var live: Clip
}

extension Engine {
    mutating func handleAdjustCommand(_ request: EngineRequest) throws -> EngineResponse {
        var response = EngineResponse(id: request.id, ok: true)
        switch request.command {
        case "adjustLayout":
            response.adjust = AdjustReply(
                basicSubgroups: AdjustLayout.basicSubgroups,
                effectsSubgroups: AdjustLayout.effectsSubgroups,
                effects: EffectCatalog.all.map { spec in
                    EffectSpecReply(id: spec.id, displayName: spec.displayName, params: spec.params.map {
                        .init(key: $0.key, label: $0.label, min: $0.range.lowerBound, max: $0.range.upperBound,
                              defaultValue: $0.defaultValue, unit: $0.unit)
                    })
                },
                maskEffectIds: AdjustLayout.maskEffects.map(\.id),
                curveTableWidth: CurveTables.width
            )
        case "lut":
            guard let path = request.path, let lut = CubeLUT.load(path: path) else {
                throw EngineError(code: "lut_unreadable", message: "Not a readable .cube 3D LUT")
            }
            response.adjust = AdjustReply(lut)
        case "clipLooks":
            guard let timelineId = request.timelineId, let clipIds = request.clipIds, let frame = request.frame else {
                throw EngineError(code: "invalid_request", message: "clipLooks requires timelineId, clipIds and frame")
            }
            let timeline = try timeline(timelineId)
            let clips = try clipIds.map { id in
                guard let clip = timeline.clip(id: id) else { throw EngineError(code: "clip_not_found", message: "No clip \(id)") }
                return clip
            }
            var sections: [String: AdjustSectionReply] = [:]
            for ids in request.sections ?? [] {
                let state = AdjustSectionState(effectIds: Set(ids), clips: clips)
                sections[ids.joined(separator: ",")] = AdjustSectionReply(hasEffects: state.hasEffects, isEnabled: state.isEnabled)
            }
            response.adjust = AdjustReply(looks: clips.map { clip in
                ClipLookState(clipId: clip.id, mediaType: clip.mediaType.rawValue, effects: clip.effects ?? [], masks: clip.masks ?? [],
                              crop: clip.cropAt(frame: frame), cropAnimated: clip.cropTrack?.isActive == true,
                              blendMode: clip.blendMode ?? .normal, edgeRounding: clip.edgeRounding, edgeSoftness: clip.edgeSoftness)
            }, sections: sections)
        case "adjust":
            guard let timelineId = request.timelineId, let clipIds = request.clipIds, !clipIds.isEmpty,
                  let frame = request.frame, let change = request.change else {
                throw EngineError(code: "invalid_request", message: "adjust requires timelineId, clipIds, frame and change")
            }
            return try adjust(timelineId: timelineId, clipIds: clipIds, frame: frame, change: change,
                              live: request.live ?? false, requestId: request.id)
        case "adjustCancel":
            for id in request.clipIds ?? [] { liveLooks[id] = nil }
        default:
            throw EngineError(code: "unknown_command", message: "Unknown command \(request.command)")
        }
        return response
    }

    /// The clip a frame shows: its live look while a drag of the same committed clip is under way.
    func liveClip(_ committed: Clip) -> Clip {
        guard let live = liveLooks[committed.id], live.base == committed else { return committed }
        return live.live
    }

    private mutating func adjust(
        timelineId: String, clipIds: [String], frame: Int, change: LookChange, live: Bool, requestId: Int
    ) throws -> EngineResponse {
        let timeline = try timeline(timelineId)
        for id in clipIds {
            guard let clip = timeline.clip(id: id) else { throw EngineError(code: "clip_not_found", message: "No clip \(id)") }
            guard [.video, .image].contains(clip.mediaType) || (clip.mediaType == .text && Self.textAllows(change.kind)) else {
                throw EngineError(code: "property_unsupported", message: "Clip \(id) can't take \(change.kind.rawValue)")
            }
        }
        var change = change
        if change.kind == .lut {
            guard let path = change.path, !path.isEmpty else { throw EngineError(code: "invalid_value", message: "lut requires path") }
            do {
                change.path = try LUTStore.store(path: path, projectId: lutProjectId, supportDirectory: LUTStore.defaultSupportDirectory)
            } catch let error as LUTStoreError {
                throw EngineError(code: "lut_invalid", message: error.errorDescription ?? "Not a valid .cube 3D LUT")
            }
        }
        var newMaskId: String?
        if change.kind == .addMask { newMaskId = UUID().uuidString }
        let write: (inout Clip) throws -> Void = { clip in try Self.apply(change, to: &clip, frame: frame, newMaskId: newMaskId) }

        if live {
            for id in clipIds {
                let base = timeline.clip(id: id)!
                var changed = base
                try write(&changed)
                liveLooks[id] = LiveLook(base: base, live: changed)
            }
            return EngineResponse(id: requestId, ok: true)
        }
        for id in clipIds { liveLooks[id] = nil }
        var response = try edit(timelineId: timelineId, actionName: change.actionName, requestId: requestId) { timeline in
            for ti in timeline.tracks.indices {
                for ci in timeline.tracks[ti].clips.indices where clipIds.contains(timeline.tracks[ti].clips[ci].id) {
                    try write(&timeline.tracks[ti].clips[ci])
                }
            }
        }
        if let newMaskId { response.adjust = AdjustReply(maskId: newMaskId) }
        return response
    }

    private static func textAllows(_ kind: LookChange.Kind) -> Bool {
        [.param, .params, .reset, .sectionEnabled, .invert, .blendMode].contains(kind)
    }

    /// Stable per-project folder for stored LUTs.
    var lutProjectId: String? {
        guard let path = projectURL?.standardizedFileURL.path else { return nil }
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in path.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        return String(hash, radix: 16)
    }

    private static func number(_ value: Double?, in range: ClosedRange<Double>, _ name: String) throws -> Double {
        guard let value, value.isFinite, range.contains(value) else {
            throw EngineError(code: "invalid_value", message: "\(name) must be between \(range.lowerBound) and \(range.upperBound)")
        }
        return value
    }

    private static func paramValue(_ change: LookChange, key: String, value: Double?) throws -> (String, String, Double) {
        guard let effectId = change.effectId, let spec = EffectCatalog.spec(id: effectId),
              let param = spec.params.first(where: { $0.key == key }) else {
            throw EngineError(code: "invalid_value", message: "Unknown effect param \(change.effectId ?? "")/\(key)")
        }
        return (effectId, key, try number(value, in: param.range, key))
    }

    static func apply(_ change: LookChange, to clip: inout Clip, frame: Int, newMaskId: String?) throws {
        var effects = clip.effects ?? []
        switch change.kind {
        case .param:
            let (id, key, value) = try paramValue(change, key: change.key ?? "", value: change.value)
            effects.upsertParam(effectId: id, key: key, value: value)
        case .params:
            for (key, value) in (change.values ?? [:]).sorted(by: { $0.key < $1.key }) {
                let (id, key, value) = try paramValue(change, key: key, value: value)
                effects.upsertParam(effectId: id, key: key, value: value)
            }
        case .curve:
            guard let channel = change.channel.flatMap(CurveChannel.init(rawValue:)), let points = change.points,
                  points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else {
                throw EngineError(code: "invalid_value", message: "curve requires channel and finite points")
            }
            effects.setCurve(channel, points: points)
        case .hueCurve:
            guard let channel = change.channel.flatMap(HueCurves.Channel.init(rawValue:)), let points = change.points,
                  points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else {
                throw EngineError(code: "invalid_value", message: "hueCurve requires channel and finite points")
            }
            effects.setHueCurve(channel, points: points)
        case .lut:
            effects.setLUT(path: change.path ?? "")
        case .lutIntensity:
            effects.setLUTIntensity(try number(change.value, in: 0...1, "intensity"))
        case .reset:
            let ids = Set(change.effectIds ?? [])
            effects.removeAll { ids.contains($0.type) }
        case .sectionEnabled:
            effects.setEnabled(Set(change.effectIds ?? []), change.enabled ?? true)
        case .invert:
            effects.setInvert(change.enabled ?? false)
        case .blendMode:
            let mode = change.blendMode ?? .normal
            clip.blendMode = mode == .normal ? nil : mode
        case .edgeRounding:
            clip.edgeRounding = try number(change.value, in: 0...1, "edgeRounding")
        case .edgeSoftness:
            clip.edgeSoftness = try number(change.value, in: 0...1, "edgeSoftness")
        case .cropInset:
            let edge: Crop.Edge
            switch change.edge {
            case "left": edge = .left
            case "top": edge = .top
            case "right": edge = .right
            case "bottom": edge = .bottom
            default: throw EngineError(code: "invalid_value", message: "cropInset requires edge left, top, right or bottom")
            }
            var crop = clip.cropAt(frame: frame)
            crop.setInset(try number(change.value, in: 0...1, "crop"), edge: edge)
            clip.writeCrop(crop, at: frame)
        case .resetCrop:
            clip.crop = Crop()
            clip.cropTrack = nil
        case .addMask:
            var mask = ClipMask(shape: change.shape ?? .rectangle)
            mask.id = newMaskId ?? mask.id
            clip.masks = (clip.masks ?? []) + [mask]
        case .removeMask:
            let kept = (clip.masks ?? []).filter { $0.id != change.maskId }
            clip.masks = kept.isEmpty ? nil : kept
        case .updateMask, .addMaskEffect, .removeMaskEffect, .maskEffectEnabled, .maskEffectParam:
            guard var masks = clip.masks, let i = masks.firstIndex(where: { $0.id == change.maskId }) else {
                throw EngineError(code: "mask_not_found", message: "No mask \(change.maskId ?? "")")
            }
            try updateMask(&masks[i], change)
            clip.masks = masks
        }
        if [.param, .params, .curve, .hueCurve, .lut, .lutIntensity, .reset, .sectionEnabled, .invert].contains(change.kind) {
            clip.effects = effects.isEmpty ? nil : effects
        }
    }

    private static func updateMask(_ mask: inout ClipMask, _ change: LookChange) throws {
        switch change.kind {
        case .updateMask:
            for (key, value) in change.values ?? [:] {
                switch key {
                case "enabled": mask.enabled = value != 0
                case "inverted": mask.inverted = value != 0
                case "cutOut": mask.removesBackground = value != 0
                case "centerX": mask.seed.geometry.centerX = try number(value, in: 0...1, key)
                case "centerY": mask.seed.geometry.centerY = try number(value, in: 0...1, key)
                case "width": mask.seed.geometry.width = try number(value, in: 0.01...2, key)
                case "height": mask.seed.geometry.height = try number(value, in: 0.01...2, key)
                case "rotation": mask.seed.geometry.rotation = try number(value, in: -180...180, key)
                case "feather": mask.feather = try number(value, in: ClipMask.featherRange, key)
                case "expansion": mask.expansion = try number(value, in: ClipMask.expansionRange, key)
                default: throw EngineError(code: "invalid_value", message: "Unknown mask field \(key)")
                }
            }
        case .addMaskEffect:
            guard let id = change.effectId, AdjustLayout.maskEffects.contains(where: { $0.id == id }),
                  let spec = EffectCatalog.spec(id: id) else {
                throw EngineError(code: "invalid_value", message: "A mask can't take effect \(change.effectId ?? "")")
            }
            mask.effects.append(spec.makeEffect())
        case .removeMaskEffect:
            mask.effects.removeAll { $0.id == change.maskEffectId }
        case .maskEffectEnabled, .maskEffectParam:
            guard let i = mask.effects.firstIndex(where: { $0.id == change.maskEffectId }) else {
                throw EngineError(code: "effect_not_found", message: "No mask effect \(change.maskEffectId ?? "")")
            }
            if change.kind == .maskEffectEnabled {
                mask.effects[i].enabled = change.enabled ?? true
            } else {
                guard let key = change.key, let spec = EffectCatalog.spec(id: mask.effects[i].type),
                      let param = spec.params.first(where: { $0.key == key }) else {
                    throw EngineError(code: "invalid_value", message: "Unknown mask effect param \(change.key ?? "")")
                }
                mask.effects[i].params[key] = EffectParam(value: try number(change.value, in: param.range, key))
            }
        default:
            break
        }
    }
}
