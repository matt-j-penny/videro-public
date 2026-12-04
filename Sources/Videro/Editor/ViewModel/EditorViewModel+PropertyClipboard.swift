import Foundation

/// One Properties-panel value copied from a clip at the playhead.
struct CopiedProperty: Equatable {
    enum Value: Equatable {
        case scalar(Double)
        case position(x: Double, y: Double)
        case crop(Crop)
    }

    let property: AnimatableProperty
    let value: Value
    /// Text scale is a font size, so it only pastes onto text, and other scale only onto non-text.
    let isText: Bool
}

extension EditorViewModel {
    /// The value the Properties panel shows for `property` on `clip` at the playhead.
    func propertyValue(_ property: AnimatableProperty, of clip: Clip) -> CopiedProperty.Value {
        let frame = activeFrame
        switch property {
        case .position:
            let topLeft = clip.topLeftAt(frame: frame)
            return .position(x: topLeft.x, y: topLeft.y)
        case .crop:
            return .crop(clip.cropAt(frame: frame))
        case .opacity:
            return .scalar(clip.rawOpacityAt(frame: frame))
        case .rotation:
            return .scalar(clip.rotationAt(frame: frame))
        case .scale:
            return .scalar(clip.mediaType == .text
                ? clip.textStyleAt(frame: frame).scaledVisualStyle.fontSize
                : clip.sizeAt(frame: frame).width)
        case .blur:
            return .scalar(clip.blurRadius(at: frame))
        case .volume:
            return .scalar(clip.inspectorVolumeDb(at: frame))
        }
    }

    func copyProperty(_ property: AnimatableProperty, from clip: Clip) {
        copiedProperty = CopiedProperty(
            property: property,
            value: propertyValue(property, of: clip),
            isText: clip.mediaType == .text
        )
    }

    /// The clips of `clipIds` a paste of the copied `property` would change.
    func propertyPasteTargets(_ property: AnimatableProperty, in clipIds: [String]) -> [String] {
        guard let copied = copiedProperty, copied.property == property else { return [] }
        return clipIds.filter { id in
            guard let clip = clipFor(id: id), clip.supportsKeyframes(for: property) else { return false }
            return property != .scale || (clip.mediaType == .text) == copied.isText
        }
    }

    /// Pastes the copied value as if it were typed into each clip's field: animated clips get a keyframe at the playhead.
    func pasteProperty(_ property: AnimatableProperty, to clipIds: [String]) {
        guard let copied = copiedProperty else { return }
        let targets = propertyPasteTargets(property, in: clipIds)
        guard !targets.isEmpty else { return }
        undo.perform(L10n.string("Paste \(L10n.string(key: property.displayName))")) {
            switch copied.value {
            case .position(let x, let y):
                commitPositions(clipIds: targets, setX: x, setY: y)
            case .crop(let crop):
                for id in targets { commitCrop(clipId: id, newCrop: crop) }
            case .scalar(let value):
                switch property {
                case .opacity:
                    for id in targets { commitOpacity(clipId: id, value: value) }
                case .rotation:
                    commitRotation(clipIds: targets, valueDeg: value)
                case .scale:
                    for id in targets {
                        if copied.isText { commitTextSize(clipId: id, value: value) } else { commitScale(clipId: id, newScale: value) }
                    }
                case .blur:
                    commitBlur(clipIds: targets, radius: value)
                case .volume:
                    for id in targets { commitVolume(clipId: id, valueDb: value) }
                case .position, .crop:
                    break
                }
            }
        }
    }
}
