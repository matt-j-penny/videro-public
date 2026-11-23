import Foundation

extension ToolExecutor {
    /// Sets or clears a speed ramp on clips; linked partners follow so audio and video stay in sync.
    func setSpeedRamp(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        try validateUnknownKeys(args, allowed: ["clipIds", "points"], path: "set_speed_ramp")
        guard let clipIds = args["clipIds"] as? [String], !clipIds.isEmpty else {
            throw ToolError("set_speed_ramp.clipIds: expected a non-empty array of clip IDs")
        }
        guard let rows = args["points"] as? [Any] else {
            throw ToolError("set_speed_ramp.points: expected an array of [position, speed] pairs ([] removes the ramp)")
        }
        let points = try rows.enumerated().map { index, row -> SpeedCurve.Point in
            guard let pair = row as? [Any], pair.count == 2,
                  let position = (pair[0] as? NSNumber)?.doubleValue, (0...1).contains(position),
                  let factor = (pair[1] as? NSNumber)?.doubleValue, SpeedCurve.factorRange.contains(factor) else {
                throw ToolError(
                    "set_speed_ramp.points[\(index)]: expected [position 0–1, speed "
                    + "\(SpeedCurve.factorRange.lowerBound)–\(SpeedCurve.factorRange.upperBound)]"
                )
            }
            return SpeedCurve.Point(position: position, factor: factor)
        }
        let curve = SpeedCurve(points: points)
        guard points.isEmpty || curve != nil else {
            throw ToolError("set_speed_ramp.points: every point has the same speed, so this isn't a ramp. Use set_clip_properties speed for a constant speed, or [] to remove a ramp.")
        }
        for id in clipIds {
            guard let clip = editor.clipFor(id: id) else { throw ToolError("Clip not found: \(id)") }
            guard clip.supportsRetiming, clip.mediaType != .text, clip.mediaType != .image else {
                throw ToolError("Clip \(id) can't be retimed; speed ramps need a video or audio clip.")
            }
            guard clip.multicamGroupId == nil else {
                throw ToolError("Clip \(id) is a multicam clip; a speed ramp would slip it out of sync with its group.")
            }
        }

        let snapshot = timelineSnapshot(editor)
        editor.undo.perform("Speed Ramp (Agent)") {
            editor.commitSpeedCurve(ids: clipIds, curve: curve)
        }
        return mutationResult(
            editor, since: snapshot, touched: clipIds,
            notes: ["The clip keeps its length and average speed; the ramp changes how fast it plays at each point."]
        )
    }
}
