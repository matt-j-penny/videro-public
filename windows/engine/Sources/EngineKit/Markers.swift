import Foundation
import VideroCore

/// Timeline marker edits from the editor, each one undo step through VideroCore's `changeMarkers`.
extension Engine {
    mutating func handleMarkerCommand(_ request: EngineRequest) throws -> EngineResponse {
        do {
            return try runMarkerCommand(request)
        } catch let error as TimelineMarkerValidationError {
            throw EngineError(code: "invalid_marker", message: MarkerTools.refusal(error).message)
        }
    }

    private mutating func runMarkerCommand(_ request: EngineRequest) throws -> EngineResponse {
        guard let timelineId = request.timelineId else {
            throw EngineError(code: "invalid_request", message: "\(request.command) requires timelineId")
        }
        switch request.command {
        case "addMarker":
            guard let frame = request.frame, frame >= 0 else {
                throw EngineError(code: "invalid_request", message: "addMarker requires frame >= 0")
            }
            var created: [TimelineMarker] = []
            var response = try changeMarkers(timelineId: timelineId, actionName: "Add Marker", requestId: request.id,
                                             creates: [TimelineMarker(name: "", startFrame: frame)]) { created = $0.created }
            response.markerId = created.first?.id
            return response
        case "updateMarker":
            guard let marker = request.marker else {
                throw EngineError(code: "invalid_request", message: "updateMarker requires marker")
            }
            return try changeMarkers(timelineId: timelineId, actionName: try Self.markerActionName(request.markerChange),
                                     requestId: request.id, updates: [marker])
        case "moveMarker":
            guard let markerId = request.markerId, let frame = request.frame else {
                throw EngineError(code: "invalid_request", message: "moveMarker requires markerId and frame")
            }
            return try moveMarker(timelineId: timelineId, markerId: markerId, frame: frame, movingEnd: request.movingEnd ?? false,
                                  preview: request.preview ?? false, snap: request.snap, requestId: request.id)
        case "deleteMarkers":
            guard let ids = request.markerIds, !ids.isEmpty else {
                throw EngineError(code: "invalid_request", message: "deleteMarkers requires markerIds")
            }
            return try changeMarkers(timelineId: timelineId, actionName: ids.count == 1 ? "Delete Marker" : "Delete Markers",
                                     requestId: request.id, deleteIds: ids)
        case "markerRequests":
            let requests = MarkerRequestRun.requests(in: try timeline(timelineId).markers)
            guard !requests.isEmpty else {
                throw EngineError(code: "no_marker_requests", message: "No open markers with a comment to apply")
            }
            var response = EngineResponse(id: request.id, ok: true)
            response.markerRequests = MarkerRequests(markerIds: requests.map(\.id), prompt: MarkerRequestRun.prompt(for: requests))
            return response
        case "markerRequestProgress":
            guard let ids = request.markerIds else {
                throw EngineError(code: "invalid_request", message: "markerRequestProgress requires markerIds")
            }
            var response = EngineResponse(id: request.id, ok: true)
            response.progress = MarkerRequestRun(markerIDs: Set(ids)).progress(in: try timeline(timelineId).markers)
            return response
        default:
            throw EngineError(code: "unknown_command", message: "Unknown command \(request.command)")
        }
    }

    private static func markerActionName(_ change: String?) throws -> String {
        switch change {
        case nil: "Edit Marker"
        case "color": "Change Marker Color"
        case "status": "Change Marker Status"
        case "comment": "Change Marker Comment"
        case "time": "Move Marker"
        case "duration": "Change Marker Duration"
        case let other?: throw EngineError(code: "invalid_request", message: "Unknown markerChange \(other)")
        }
    }

    /// Applies one marker change as one undoable action; an invalid change throws its validation error and records nothing.
    mutating func changeMarkers(
        timelineId: String,
        actionName: String,
        requestId: Int,
        preview: Bool = false,
        creates: [TimelineMarker] = [],
        updates: [TimelineMarker] = [],
        deleteIds: [String] = [],
        receipt: (TimelineMarkerChangeReceipt) -> Void = { _ in }
    ) throws -> EngineResponse {
        var refusal: Error?
        let response = try edit(timelineId: timelineId, actionName: actionName, requestId: requestId, preview: preview) { timeline in
            do {
                receipt(try timeline.changeMarkers(creates: creates, updates: updates, deleteIds: deleteIds,
                                                   defaultName: { "Marker \($0)" }))
            } catch {
                refusal = error
            }
        }
        if let refusal { throw refusal }
        return response
    }

    /// A ruler drag: `frame` is where the marker's start (or end) goes, snapped as the Mac timeline snaps it.
    private mutating func moveMarker(
        timelineId: String, markerId: String, frame: Int, movingEnd: Bool, preview: Bool, snap: SnapRequest?, requestId: Int
    ) throws -> EngineResponse {
        let timeline = try timeline(timelineId)
        guard let original = timeline.markers.first(where: { $0.id == markerId }) else {
            throw EngineError(code: "marker_not_found", message: "No marker \(markerId)")
        }
        let result = snapped(frame, probes: original.dragSnapProbes(movingEnd: movingEnd), in: timeline, excluding: [],
                             excludingMarkerId: markerId, request: snap)
        var response = try changeMarkers(
            timelineId: timelineId, actionName: movingEnd ? "Change Marker Duration" : "Move Marker", requestId: requestId,
            preview: preview, updates: [original.dragged(to: result.position, movingEnd: movingEnd)]
        )
        response.snap = result.reply
        return response
    }
}
