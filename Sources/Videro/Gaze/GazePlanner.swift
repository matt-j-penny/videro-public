import Foundation

/// Turns sampled head poses into camera, away, and no-face stretches on the timeline.
enum GazePlanner {
    /// Below this camera-to-screen separation the two looks can't be told apart by head pose.
    static let minimumSeparationDegrees = 4.0
    /// Radius around the camera pose that counts as a camera look when there is no screen pose to compare with.
    static let fallbackRadiusDegrees = 8.0
    /// How far a pose may sit off the camera-to-screen line before it counts as looking elsewhere.
    static let offAxisLimitDegrees = 20.0

    enum Direction: String, Sendable {
        case camera, away, noFace
    }

    struct Sample: Equatable, Sendable {
        let frame: Int
        let pose: HeadPose?
    }

    struct Calibration: Equatable, Sendable {
        let camera: HeadPose
        let screen: HeadPose

        var separation: Double { camera.distance(to: screen) }
    }

    struct CameraLook: Equatable, Sendable {
        let range: FrameRange
        let cameraShare: Double
    }

    struct Run: Equatable, Sendable {
        let range: FrameRange
        let direction: Direction
    }

    enum CalibrationError: Error, Equatable {
        case noFace(String)
    }

    /// The speaker's median camera and screen poses over ranges where each look is known.
    static func calibration(samples: [Sample], camera: FrameRange, screen: FrameRange) throws -> Calibration {
        guard let cameraPose = medianPose(samples, in: camera) else { throw CalibrationError.noFace("cameraFrames") }
        guard let screenPose = medianPose(samples, in: screen) else { throw CalibrationError.noFace("screenFrames") }
        return Calibration(camera: cameraPose, screen: screenPose)
    }

    /// Camera while the pose sits on the camera's half of the camera-to-screen line and near it.
    static func direction(of pose: HeadPose?, calibration: Calibration) -> Direction {
        guard let pose else { return .noFace }
        let camera = calibration.camera, screen = calibration.screen
        guard calibration.separation >= minimumSeparationDegrees else {
            return pose.distance(to: camera) <= fallbackRadiusDegrees ? .camera : .away
        }
        let axisYaw = (screen.yaw - camera.yaw) / calibration.separation
        let axisPitch = (screen.pitch - camera.pitch) / calibration.separation
        let offsetYaw = pose.yaw - camera.yaw, offsetPitch = pose.pitch - camera.pitch
        let along = offsetYaw * axisYaw + offsetPitch * axisPitch
        let across = abs(offsetYaw * axisPitch - offsetPitch * axisYaw)
        return along < calibration.separation / 2 && across <= offAxisLimitDegrees ? .camera : .away
    }

    /// Camera stretches at least `minimumFrames` long. Glances away up to `maximumGlanceFrames` stay inside a stretch.
    static func cameraLooks(
        _ samples: [(frame: Int, direction: Direction)],
        sampleInterval: Int,
        maximumGlanceFrames: Int,
        minimumFrames: Int,
        endFrame: Int
    ) -> [CameraLook] {
        var looks: [CameraLook] = []
        var start: Int?
        var lastCameraEnd = 0

        func close() {
            guard let open = start else { return }
            let range = FrameRange(start: open, end: lastCameraEnd)
            let inside = samples.filter { $0.frame >= range.start && $0.frame < range.end }
            if range.length >= minimumFrames, !inside.isEmpty {
                let camera = inside.filter { $0.direction == .camera }.count
                looks.append(CameraLook(range: range, cameraShare: Double(camera) / Double(inside.count)))
            }
            start = nil
        }

        for sample in samples where sample.direction == .camera {
            if start != nil, sample.frame - lastCameraEnd > maximumGlanceFrames { close() }
            if start == nil { start = sample.frame }
            lastCameraEnd = min(endFrame, sample.frame + sampleInterval)
        }
        close()
        return looks
    }

    /// Consecutive samples with the same direction, each running until the next sample.
    static func runs(_ samples: [(frame: Int, direction: Direction)], sampleInterval: Int, endFrame: Int) -> [Run] {
        var runs: [Run] = []
        for (index, sample) in samples.enumerated() {
            let next = index + 1 < samples.count ? samples[index + 1].frame : endFrame
            let end = min(endFrame, min(next, sample.frame + sampleInterval))
            guard end > sample.frame else { continue }
            if let last = runs.last, last.direction == sample.direction, last.range.end == sample.frame {
                runs[runs.count - 1] = Run(range: FrameRange(start: last.range.start, end: end), direction: sample.direction)
            } else {
                runs.append(Run(range: FrameRange(start: sample.frame, end: end), direction: sample.direction))
            }
        }
        return runs
    }

    private static func medianPose(_ samples: [Sample], in range: FrameRange) -> HeadPose? {
        median(samples.filter { $0.frame >= range.start && $0.frame < range.end }.compactMap(\.pose))
    }

    private static func median(_ poses: [HeadPose]) -> HeadPose? {
        guard !poses.isEmpty else { return nil }
        let yaws = poses.map(\.yaw).sorted(), pitches = poses.map(\.pitch).sorted()
        return HeadPose(yaw: yaws[yaws.count / 2], pitch: pitches[pitches.count / 2])
    }
}
