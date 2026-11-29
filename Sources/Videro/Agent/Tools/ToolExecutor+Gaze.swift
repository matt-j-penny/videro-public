import Foundation

extension ToolExecutor {
    private static let analyzeGazeAllowedKeys: Set<String> = [
        "trackIndex", "startFrame", "endFrame", "cameraFrames", "screenFrames", "minimumSeconds",
    ]
    private static let analyzeGazeRunLimit = 400
    private static let analyzeGazeMinimumSecondsRange = 1.0...60.0
    private static let analyzeGazeDefaultMinimumSeconds = 5.0

    func analyzeGaze(_ editor: EditorViewModel, _ args: [String: Any]) async throws -> ToolResult {
        try validateUnknownKeys(args, allowed: Self.analyzeGazeAllowedKeys, path: "analyze_gaze")
        let tracks = editor.timeline.tracks
        guard let rawTrackIndex = args["trackIndex"] else {
            throw ToolError("analyze_gaze: trackIndex is required. Pass the webcam's video track index from get_timeline.")
        }
        guard let trackIndex = exactJSONInt(rawTrackIndex) else {
            throw ToolError("analyze_gaze: trackIndex must be an integer.")
        }
        guard tracks.indices.contains(trackIndex) else {
            throw ToolError("analyze_gaze: trackIndex \(trackIndex) is out of range (valid range: 0..\(tracks.count - 1)).")
        }
        guard tracks[trackIndex].type == .video else {
            throw ToolError("analyze_gaze: track \(trackIndex) is not a video track. Pass the webcam's video track index.")
        }
        let fps = editor.timeline.fps
        let timelineId = editor.activeTimelineId
        let clips = tracks[trackIndex].clips.sorted { $0.startFrame < $1.startFrame }
        guard fps > 0, let trackEnd = clips.map(\.endFrame).max(), trackEnd > 0 else {
            throw ToolError("analyze_gaze: track \(trackIndex) has no clips.")
        }

        let start = try Self.gazeFrame(args, key: "startFrame", default: 0, trackEnd: trackEnd)
        let end = try Self.gazeFrame(args, key: "endFrame", default: trackEnd, trackEnd: trackEnd)
        guard end > start else { throw ToolError("analyze_gaze: endFrame must be greater than startFrame.") }
        let window = FrameRange(start: start, end: end)
        guard let cameraRange = try Self.gazeRange(args, key: "cameraFrames", trackEnd: trackEnd),
              let screenRange = try Self.gazeRange(args, key: "screenFrames", trackEnd: trackEnd) else {
            throw ToolError("analyze_gaze: cameraFrames and screenFrames are required: a range where the speaker clearly talks to camera and one where they clearly look at their screen.")
        }
        let minimumSeconds: Double
        if args["minimumSeconds"] != nil {
            let range = Self.analyzeGazeMinimumSecondsRange
            guard let value = args.double("minimumSeconds"), value.isFinite, range.contains(value) else {
                throw ToolError("analyze_gaze: minimumSeconds must be a finite number from \(range.lowerBound) through \(range.upperBound).")
            }
            minimumSeconds = value
        } else {
            minimumSeconds = Self.analyzeGazeDefaultMinimumSeconds
        }

        let interval = max(1, fps / 2)
        let sampleFrames = Set([window, cameraRange, screenRange].flatMap { range in
            stride(from: (range.start + interval - 1) / interval * interval, to: range.end, by: interval)
        }).sorted()

        var samples: [GazePlanner.Sample] = []
        var unmeasuredClipIds: [String] = []
        for clip in clips {
            let frames = sampleFrames.filter { $0 >= clip.startFrame && $0 < clip.endFrame }
            guard !frames.isEmpty else { continue }
            try Task.checkCancellation()
            guard clip.mediaType == .video, clip.speedCurve == nil, clip.speed > 0,
                  let url = editor.mediaResolver.resolveURL(for: clip.mediaRef) else {
                unmeasuredClipIds.append(clip.id)
                continue
            }
            let sourceSeconds = frames.map { (Double(clip.trimStartFrame) + Double($0 - clip.startFrame) * clip.speed) / Double(fps) }
            do {
                let poses = try await HeadPoseSampler.poses(
                    url: url, sourceSeconds: sourceSeconds, tolerance: Double(interval) / Double(fps) / 2
                )
                samples += zip(frames, poses).map { GazePlanner.Sample(frame: $0, pose: $1) }
            } catch let cancellation as CancellationError {
                throw cancellation
            } catch {
                Log.agent.error("analyze gaze failed clip=\(clip.id): \(error.localizedDescription)")
                unmeasuredClipIds.append(clip.id)
            }
        }
        try Task.checkCancellation()
        guard editor.activeTimelineId == timelineId,
              editor.timeline.tracks.indices.contains(trackIndex),
              editor.timeline.tracks[trackIndex].clips.sorted(by: { $0.startFrame < $1.startFrame }) == clips else {
            throw ToolError("analyze_gaze: the track changed while it was analyzed. Run analyze_gaze again.")
        }

        let calibration: GazePlanner.Calibration
        do {
            calibration = try GazePlanner.calibration(samples: samples, camera: cameraRange, screen: screenRange)
        } catch GazePlanner.CalibrationError.noFace(let key) {
            throw ToolError("analyze_gaze: no face found in \(key). Pass a range where the speaker is clearly in frame.")
        }
        let windowSamples = samples
            .filter { $0.frame >= window.start && $0.frame < window.end }
            .map { (frame: $0.frame, direction: GazePlanner.direction(of: $0.pose, calibration: calibration)) }
        guard !windowSamples.isEmpty else {
            throw ToolError("analyze_gaze: could not read the video in this range.")
        }

        let looks = GazePlanner.cameraLooks(
            windowSamples,
            sampleInterval: interval,
            maximumGlanceFrames: fps,
            minimumFrames: Int((minimumSeconds * Double(fps)).rounded()),
            endFrame: window.end
        )
        let runs = GazePlanner.runs(windowSamples, sampleInterval: interval, endFrame: window.end)
        func share(_ direction: GazePlanner.Direction) -> NSDecimalNumber {
            Self.round2(Double(windowSamples.filter { $0.direction == direction }.count) / Double(windowSamples.count))
        }

        var out: [String: Any] = [
            "trackIndex": trackIndex,
            "fps": fps,
            "window": [window.start, window.end],
            "samplesPerSecond": Self.round2(Double(fps) / Double(interval)),
            "calibration": Self.gazeCalibrationPayload(calibration),
            "share": ["camera": share(.camera), "away": share(.away), "noFace": share(.noFace)],
            "minimumSeconds": minimumSeconds,
            "cameraLooks": looks.map {
                [
                    "startFrame": $0.range.start,
                    "endFrame": $0.range.end,
                    "seconds": Self.round2(Double($0.range.length) / Double(fps)),
                    "cameraShare": Self.round2($0.cameraShare),
                ]
            },
            "runs": runs.prefix(Self.analyzeGazeRunLimit).map { [$0.range.start, $0.range.end, $0.direction.rawValue] },
        ]
        if runs.count > Self.analyzeGazeRunLimit { out["totalRuns"] = runs.count }
        if !unmeasuredClipIds.isEmpty { out["unmeasuredClipIds"] = unmeasuredClipIds }
        return .ok(agentJSONString(out) ?? "{}")
    }

    private static func round2(_ value: Double) -> NSDecimalNumber {
        NSDecimalNumber(string: String(format: "%.2f", value))
    }

    private static func gazeCalibrationPayload(_ calibration: GazePlanner.Calibration) -> [String: Any] {
        var payload: [String: Any] = [
            "camera": ["yaw": round2(calibration.camera.yaw), "pitch": round2(calibration.camera.pitch)],
            "screen": ["yaw": round2(calibration.screen.yaw), "pitch": round2(calibration.screen.pitch)],
            "separationDegrees": round2(calibration.separation),
        ]
        if calibration.separation < GazePlanner.minimumSeparationDegrees {
            payload["warning"] = "Camera and screen looks are too close to separate by head pose. Judge these clips by eye."
        }
        return payload
    }

    private static func gazeFrame(_ args: [String: Any], key: String, default fallback: Int, trackEnd: Int) throws -> Int {
        guard let raw = args[key] else { return fallback }
        guard let frame = exactJSONInt(raw), (0...trackEnd).contains(frame) else {
            throw ToolError("analyze_gaze: \(key) must be an integer from 0 through \(trackEnd).")
        }
        return frame
    }

    private static func gazeRange(_ args: [String: Any], key: String, trackEnd: Int) throws -> FrameRange? {
        guard let raw = args[key] else { return nil }
        guard let pair = raw as? [Any], pair.count == 2,
              let start = exactJSONInt(pair[0]), let end = exactJSONInt(pair[1]),
              start >= 0, end > start, end <= trackEnd else {
            throw ToolError("analyze_gaze: \(key) must be [startFrame, endFrame] with 0 ≤ start < end ≤ \(trackEnd).")
        }
        return FrameRange(start: start, end: end)
    }
}
