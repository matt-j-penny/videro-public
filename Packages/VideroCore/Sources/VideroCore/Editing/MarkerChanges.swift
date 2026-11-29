import Foundation

public struct TimelineMarkerChangeReceipt: Equatable, Sendable {
    public var created: [TimelineMarker]
    public var updated: [TimelineMarker]
    public var deletedIds: [String]

    public var isEmpty: Bool { created.isEmpty && updated.isEmpty && deletedIds.isEmpty }
}

extension Timeline {
    /// Validates and applies marker creates, updates and deletes together; nothing changes when any is invalid.
    /// `defaultName` names an unnamed marker by number, e.g. "Marker 3".
    public mutating func changeMarkers(
        creates: [TimelineMarker] = [],
        updates: [TimelineMarker] = [],
        deleteIds: [String] = [],
        defaultName: (Int) -> String
    ) throws -> TimelineMarkerChangeReceipt {
        let deleteSet = Set(deleteIds)
        guard deleteSet.count == deleteIds.count, deleteSet.isSubset(of: Set(markers.map(\.id))) else {
            throw TimelineMarkerValidationError.invalidRange
        }
        func validated(_ marker: TimelineMarker) throws -> TimelineMarker {
            let trimmed = marker.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = trimmed.isEmpty ? nextMarkerName(excludingMarkerId: marker.id, defaultName: defaultName) : trimmed
            guard name.count <= TimelineMarker.maximumNameLength,
                  name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
                throw TimelineMarkerValidationError.invalidName
            }
            guard marker.comment.count <= TimelineMarker.maximumCommentLength else {
                throw TimelineMarkerValidationError.invalidComment
            }
            let end = marker.startFrame.addingReportingOverflow(marker.durationFrames)
            let components = [marker.color.r, marker.color.g, marker.color.b, marker.color.a]
            guard marker.startFrame >= 0, marker.durationFrames >= 0, !end.overflow,
                  components.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else {
                throw TimelineMarkerValidationError.invalidRange
            }
            var marker = marker
            marker.name = name
            return marker
        }

        var next = markers
        var updated: [TimelineMarker] = []
        for marker in try updates.map(validated) {
            guard !deleteSet.contains(marker.id), let index = next.firstIndex(where: { $0.id == marker.id }) else {
                throw TimelineMarkerValidationError.invalidRange
            }
            if marker != next[index] { next[index] = marker; updated.append(marker) }
        }
        next.removeAll { deleteSet.contains($0.id) }
        let created = try creates.map(validated)
        next += created
        next.sort(by: TimelineMarker.displayOrder)
        guard next != markers else { return TimelineMarkerChangeReceipt(created: [], updated: [], deletedIds: []) }
        markers = next
        return TimelineMarkerChangeReceipt(created: created, updated: updated, deletedIds: deleteIds)
    }

    private func nextMarkerName(excludingMarkerId id: String, defaultName: (Int) -> String) -> String {
        let names = Set(markers.filter { $0.id != id }.map(\.name))
        var number = 1
        while names.contains(defaultName(number)) { number += 1 }
        return defaultName(number)
    }
}

/// manage_markers: one marker created, changed or deleted per call.
public enum MarkerTools {
    private struct ManageMarkersInput: DecodableToolArgs {
        let action: String
        let markerId: String?
        let name: String?
        let startFrame: Int?
        let durationFrames: Int?
        let color: String?
        let comment: String?
        let status: String?
        static let allowedKeys: Set<String> = [
            "action", "markerId", "name", "startFrame", "durationFrames", "color", "comment", "status",
        ]
        var hasPatch: Bool {
            name != nil || startFrame != nil || durationFrames != nil || color != nil || comment != nil || status != nil
        }
    }

    public struct Change {
        public var creates: [TimelineMarker] = []
        public var updates: [TimelineMarker] = []
        public var deleteIds: [String] = []
        public var actionName: String
    }

    public static func change(_ project: AgentProjectState, _ args: [String: Any]) throws -> Change {
        let input: ManageMarkersInput = try decodeToolArgs(args, path: "manage_markers")
        let status: TimelineMarker.Status? = try input.status.map {
            guard let status = TimelineMarker.Status(rawValue: $0) else {
                throw ToolError("status must be open, review, or resolved.")
            }
            return status
        }
        switch input.action {
        case "create":
            guard let start = input.startFrame else { throw ToolError("create requires startFrame.") }
            let marker = TimelineMarker(
                name: input.name ?? "", startFrame: start,
                durationFrames: input.durationFrames ?? 0,
                color: try parseColorHex(input.color, path: "color") ?? TimelineMarker.defaultColor,
                comment: input.comment ?? "",
                status: status ?? .open
            )
            return Change(creates: [marker], actionName: "Add Marker (Agent)")
        case "update":
            guard let id = input.markerId, input.hasPatch else {
                throw ToolError("update requires markerId and at least one field to change.")
            }
            guard var marker = project.timeline.markers.first(where: { $0.id == id }) else {
                throw ToolError("Unknown markerId '\(id)'.")
            }
            if let value = input.name { marker.name = value }
            if let value = input.startFrame { marker.startFrame = value }
            if let value = input.durationFrames { marker.durationFrames = value }
            if let value = try parseColorHex(input.color, path: "color") { marker.color = value }
            if let value = input.comment { marker.comment = value }
            if let status { marker.status = status }
            return Change(updates: [marker], actionName: "Change Marker (Agent)")
        case "delete":
            guard let id = input.markerId else { throw ToolError("delete requires markerId.") }
            return Change(deleteIds: [id], actionName: "Delete Marker (Agent)")
        default:
            throw ToolError("action must be create, update, or delete.")
        }
    }

    /// The tool error for a marker change the timeline refused.
    public static func refusal(_ error: Error) -> ToolError {
        switch error as? TimelineMarkerValidationError {
        case .invalidName:
            ToolError("Marker names must be single lines of at most \(TimelineMarker.maximumNameLength) characters.")
        case .invalidComment:
            ToolError("Marker comments must be at most \(TimelineMarker.maximumCommentLength) characters.")
        default:
            ToolError("Marker frames must be non-negative integer ranges and every ID must exist.")
        }
    }

    public static func reply(_ receipt: TimelineMarkerChangeReceipt) -> String {
        var payload: [String: Any] = [:]
        if let marker = receipt.created.first { payload["created"] = TimelineReading.timelineMarkerDict(marker) }
        if let marker = receipt.updated.first { payload["updated"] = TimelineReading.timelineMarkerDict(marker) }
        if let id = receipt.deletedIds.first { payload["deletedMarkerId"] = id }
        if payload.isEmpty { payload["noOp"] = true }
        return agentJSONString(payload) ?? "{}"
    }
}
