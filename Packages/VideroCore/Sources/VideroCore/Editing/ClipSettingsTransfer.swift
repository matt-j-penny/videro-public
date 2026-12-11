import Foundation

/// Which clips took copied settings and which already matched.
public struct ClipSettingsTransferResult: Sendable, Equatable {
    public let changedClipIds: [String]
    public let unchangedClipIds: [String]
}

extension Clip {
    /// This clip with `source`'s static look for its media type; timing, content and animation tracks stay its own.
    public func applyingStaticSettings(
        from source: Clip, canvasWidth: Double, canvasHeight: Double, measure: TextMeasurer
    ) rethrows -> Clip {
        var result = self
        let blurTrack = blurKeyframeTrack
        let effects: [Effect]? = source.effects?.compactMap { effect in
            if source.mediaType == .text, effect.type == Effect.gaussianBlurType { return nil }
            var effect = effect
            effect.params = effect.params.mapValues { param in
                var param = param
                param.track = nil
                return param
            }
            return effect
        }
        result.effects = effects?.isEmpty == false ? effects : nil

        switch source.mediaType {
        case .audio:
            result.volume = source.volume
        case .text:
            result.opacity = source.opacity
            result.textStyle = source.textStyle
            result.textAnimation = source.textAnimation
            result.textFillMode = source.textFillMode
            _ = try result.fitTextToContent(canvasWidth: canvasWidth, canvasHeight: canvasHeight, measure: measure)
            result.transform.centerX = source.transform.centerX
            result.transform.centerY = source.transform.centerY
            result.transform.rotation = source.transform.rotation
            result.transform.flipHorizontal = source.transform.flipHorizontal
            result.transform.flipVertical = source.transform.flipVertical
        case .shape:
            result.opacity = source.opacity
            result.transform = source.transform
            result.shape = source.shape
            result.blendMode = source.blendMode
        case .video, .image, .lottie, .template, .sequence:
            result.opacity = source.opacity
            result.transform = source.transform
            result.crop = source.crop
            result.edgeRounding = source.edgeRounding
            result.edgeSoftness = source.edgeSoftness
            result.blendMode = source.blendMode
        case .subtitle:
            // Asset-only type; never a clip's mediaType.
            break
        }
        if let blurTrack { result.setBlurKeyframeTrack(blurTrack) }
        return result
    }
}

extension Array where Element == ClipClipboardEntry {
    /// The clip Paste Settings copies onto `mediaType` clips: the only copied clip of that type.
    public func settingsSource(for mediaType: ClipType) -> Clip? {
        let sources = map(\.clip).filter { $0.mediaType == mediaType }
        return sources.count == 1 ? sources[0] : nil
    }
}

extension Timeline {
    /// The clips of `clipIds` Paste Settings changes: those sharing `source`'s media type, other than the source.
    public func clipSettingsTargets(in clipIds: [String], from source: Clip) -> [String] {
        clipIds.filter { $0 != source.id && clip(id: $0)?.mediaType == source.mediaType }
    }

    /// Applies `source`'s static settings to `targetClipIds` (deduplicated). Every target must share its media type;
    /// the source itself is left as it is.
    @discardableResult
    public mutating func applyClipSettings(
        from source: Clip, to targetClipIds: [String], measure: TextMeasurer
    ) throws -> ClipSettingsTransferResult {
        var seen = Set<String>()
        let targetClipIds = targetClipIds.filter { seen.insert($0).inserted }
        guard !targetClipIds.isEmpty else { throw ToolError("Provide at least one target clip.") }

        var replacements: [String: Clip] = [:]
        for clipId in targetClipIds {
            guard let target = clip(id: clipId) else { throw ToolError("Clip not found: \(clipId)") }
            guard target.mediaType == source.mediaType else {
                throw ToolError("Clip \(clipId) is \(target.mediaType.rawValue); copied settings require \(source.mediaType.rawValue) clips.")
            }
            replacements[clipId] = clipId == source.id
                ? target
                : try target.applyingStaticSettings(from: source, canvasWidth: Double(width), canvasHeight: Double(height), measure: measure)
        }
        let changed = targetClipIds.filter { clip(id: $0) != replacements[$0] }
        for id in changed {
            modifyClip(id: id) { $0 = replacements[id]! }
        }
        let changedSet = Set(changed)
        return ClipSettingsTransferResult(changedClipIds: changed, unchangedClipIds: targetClipIds.filter { !changedSet.contains($0) })
    }
}
