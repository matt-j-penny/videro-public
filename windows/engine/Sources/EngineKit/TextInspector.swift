import Foundation
import VideroCore

/// One Text inspector edit, applied to every selected text clip with VideroCore's text rules.
public struct TextChange: Decodable, Sendable {
    public enum Kind: String, Decodable, Sendable {
        case field, reset, content, fillMode
    }

    public var kind: Kind
    public var field: TextStyleField?
    public var value: TextStyleFieldValue?
    /// reset: the fields to put back to the fill mode's defaults.
    public var fields: [TextStyleField]?
    public var content: String?
    public var fillMode: TextFillMode?
}

public struct TextFieldSpec: Encodable, Sendable {
    public var id: TextStyleField
    public var kind: TextStyleField.Kind
    public var min: Double?
    public var max: Double?
}

/// A text clip's base style as the Text inspector shows it.
public struct ClipTextState: Encodable, Sendable {
    public var clipId: String
    public var content: String
    public var fillMode: TextFillMode
    public var fields: [TextStyleField: TextStyleFieldValue]
}

/// A class so the reply adds one pointer to every EngineResponse, whose debug-build stack frames are already deep.
public final class TextReply: Encodable, Sendable {
    public let fields: [TextFieldSpec]?
    public let groups: [String: [TextStyleField]]?
    public let fillModes: [NamedValue]?
    public let fontCases: [NamedValue]?
    public let texts: [ClipTextState]?

    init(fields: [TextFieldSpec]? = nil, groups: [String: [TextStyleField]]? = nil, fillModes: [NamedValue]? = nil,
         fontCases: [NamedValue]? = nil, texts: [ClipTextState]? = nil) {
        (self.fields, self.groups, self.fillModes, self.fontCases, self.texts) = (fields, groups, fillModes, fontCases, texts)
    }
}

extension Engine {
    mutating func handleTextCommand(_ request: EngineRequest) throws -> EngineResponse {
        var response = EngineResponse(id: request.id, ok: true)
        switch request.command {
        case "textLayout":
            response.text = TextReply(
                fields: TextStyleField.allCases.map { TextFieldSpec(id: $0, kind: $0.kind, min: $0.range?.lowerBound, max: $0.range?.upperBound) },
                groups: [
                    "traits": TextStyleField.traits, "outline": TextStyleField.outlineGroup,
                    "shadow": TextStyleField.shadowGroup, "background": TextStyleField.backgroundGroup,
                ],
                fillModes: TextFillMode.allCases.map { NamedValue(id: $0.rawValue, displayName: $0.displayName) },
                fontCases: TextStyle.FontCase.allCases.map { NamedValue(id: $0.rawValue, displayName: $0.label) }
            )
        case "clipTexts":
            guard let timelineId = request.timelineId, let clipIds = request.clipIds else {
                throw EngineError(code: "invalid_request", message: "clipTexts requires timelineId and clipIds")
            }
            let clips = try textClips(clipIds, in: try timeline(timelineId))
            response.text = TextReply(texts: clips.map { clip in
                let fillMode = clip.textFillMode ?? .color
                let style = clip.textStyle ?? fillMode.styleDefaults
                return ClipTextState(
                    clipId: clip.id, content: clip.textContent ?? "", fillMode: fillMode,
                    fields: Dictionary(uniqueKeysWithValues: TextStyleField.allCases.map { ($0, $0.value(in: style)) })
                )
            })
        case "text":
            guard let timelineId = request.timelineId, let clipIds = request.clipIds, !clipIds.isEmpty,
                  let change = request.textChange else {
                throw EngineError(code: "invalid_request", message: "text requires timelineId, clipIds and textChange")
            }
            return try editText(timelineId: timelineId, clipIds: clipIds, change: change, live: request.live ?? false, requestId: request.id)
        default:
            throw EngineError(code: "unknown_command", message: "Unknown command \(request.command)")
        }
        return response
    }

    private func textClips(_ clipIds: [String], in timeline: Timeline) throws -> [Clip] {
        try clipIds.map { id in
            guard let clip = timeline.clip(id: id) else { throw EngineError(code: "clip_not_found", message: "No clip \(id)") }
            guard clip.mediaType == .text else { throw EngineError(code: "property_unsupported", message: "Clip \(id) is not text") }
            return clip
        }
    }

    private mutating func editText(
        timelineId: String, clipIds: [String], change: TextChange, live: Bool, requestId: Int
    ) throws -> EngineResponse {
        let timeline = try timeline(timelineId)
        _ = try textClips(clipIds, in: timeline)
        let canvasWidth = Double(timeline.width), canvasHeight = Double(timeline.height)
        let measure = measurer(requestId)
        let actionName: String
        let write: (inout Clip) throws -> Void
        switch change.kind {
        case .field:
            guard let field = change.field, let value = change.value else {
                throw EngineError(code: "invalid_request", message: "field requires field and value")
            }
            var probe = TextStyle()
            do {
                try field.write(value, to: &probe)
            } catch {
                let range = field.range.map { " between \($0.lowerBound) and \($0.upperBound)" } ?? ""
                throw EngineError(code: "invalid_value", message: "\(field.rawValue) needs a \(field.kind.rawValue)\(range)")
            }
            actionName = "Change Clip Property"
            write = { clip in
                try clip.editTextStyle(fitToContent: field.affectsLayout, canvasWidth: canvasWidth, canvasHeight: canvasHeight,
                                       measure: measure) { try field.write(value, to: &$0) }
            }
        case .reset:
            guard let fields = change.fields, !fields.isEmpty else {
                throw EngineError(code: "invalid_request", message: "reset requires fields")
            }
            actionName = "Change Clip Property"
            write = { clip in
                let defaults = (clip.textFillMode ?? .color).styleDefaults
                try clip.editTextStyle(fitToContent: fields.contains(where: \.affectsLayout), canvasWidth: canvasWidth,
                                       canvasHeight: canvasHeight, measure: measure) { style in
                    for field in fields { field.reset(&style, to: defaults) }
                }
            }
        case .content:
            guard let content = change.content, clipIds.count == 1 else {
                throw EngineError(code: "invalid_request", message: "content requires content and one clip")
            }
            actionName = "Change Text"
            write = { try $0.setTextContent(content, canvasWidth: canvasWidth, canvasHeight: canvasHeight, measure: measure) }
        case .fillMode:
            guard let fillMode = change.fillMode else { throw EngineError(code: "invalid_request", message: "fillMode requires fillMode") }
            actionName = "Change Clip Property"
            write = { $0.setTextFillMode(fillMode) }
        }
        return try editClips(timelineId: timelineId, clipIds: clipIds, actionName: actionName, live: live, requestId: requestId, write)
    }
}
