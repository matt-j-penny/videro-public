import Testing
@testable import Videro

@Suite("Gaze planner")
struct GazePlannerTests {
    private typealias Direction = GazePlanner.Direction

    private static func samples(_ pattern: [(Direction, Int)], interval: Int = 15) -> [(frame: Int, direction: Direction)] {
        var frame = 0
        return pattern.flatMap { direction, count in
            (0..<count).map { _ in
                defer { frame += interval }
                return (frame: frame, direction: direction)
            }
        }
    }

    private static let calibration = GazePlanner.Calibration(
        camera: HeadPose(yaw: -4, pitch: 5), screen: HeadPose(yaw: -2, pitch: 20)
    )

    @Test(arguments: [
        (HeadPose(yaw: -5, pitch: 6), Direction.camera),
        (HeadPose(yaw: -7, pitch: -23), Direction.camera),
        (HeadPose(yaw: -1, pitch: 18), Direction.away),
        (HeadPose(yaw: -32, pitch: 5), Direction.away),
    ])
    func judgesPosesAlongTheCameraToScreenLine(pose: HeadPose, expected: GazePlanner.Direction) {
        #expect(GazePlanner.direction(of: pose, calibration: Self.calibration) == expected)
        #expect(GazePlanner.direction(of: nil, calibration: Self.calibration) == .noFace)
    }

    @Test func closeLooksFallBackToARadiusAroundTheCamera() {
        let calibration = GazePlanner.Calibration(camera: HeadPose(yaw: 0, pitch: 0), screen: HeadPose(yaw: 0, pitch: 2))
        #expect(GazePlanner.direction(of: HeadPose(yaw: 0, pitch: 6), calibration: calibration) == .camera)
        #expect(GazePlanner.direction(of: HeadPose(yaw: 0, pitch: 12), calibration: calibration) == .away)
    }

    @Test func calibrationTakesTheMedianPoseOfEachRange() throws {
        let samples = [(0, 5.0), (15, 4), (30, 30), (45, 6), (60, 20), (75, 22), (90, 21)].map {
            GazePlanner.Sample(frame: $0.0, pose: HeadPose(yaw: -2, pitch: $0.1))
        }
        let calibration = try GazePlanner.calibration(
            samples: samples, camera: FrameRange(start: 0, end: 60), screen: FrameRange(start: 60, end: 105)
        )
        #expect(calibration.camera == HeadPose(yaw: -2, pitch: 6))
        #expect(calibration.screen == HeadPose(yaw: -2, pitch: 21))
    }

    @Test func calibrationRangeWithoutAFaceIsRefused() {
        let samples = [GazePlanner.Sample(frame: 0, pose: nil), GazePlanner.Sample(frame: 30, pose: HeadPose(yaw: 0, pitch: 20))]
        #expect(throws: GazePlanner.CalibrationError.noFace("cameraFrames")) {
            try GazePlanner.calibration(samples: samples, camera: FrameRange(start: 0, end: 15), screen: FrameRange(start: 30, end: 45))
        }
    }

    @Test func cameraLooksKeepBriefGlancesAndDropShortLooks() {
        let samples = Self.samples([(.camera, 6), (.away, 1), (.camera, 6), (.away, 4), (.camera, 4)])
        let looks = GazePlanner.cameraLooks(samples, sampleInterval: 15, maximumGlanceFrames: 30, minimumFrames: 150, endFrame: 315)
        #expect(looks.count == 1)
        #expect(looks.first?.range == FrameRange(start: 0, end: 195))
        #expect(looks.first.map { abs($0.cameraShare - 12.0 / 13.0) < 0.0001 } == true)
    }

    @Test func runsMergeSameDirectionAndStopAtGaps() {
        let samples: [(frame: Int, direction: Direction)] = [
            (0, .camera), (15, .camera), (30, .away), (90, .away), (105, .noFace),
        ]
        let runs = GazePlanner.runs(samples, sampleInterval: 15, endFrame: 112)
        #expect(runs == [
            GazePlanner.Run(range: FrameRange(start: 0, end: 30), direction: .camera),
            GazePlanner.Run(range: FrameRange(start: 30, end: 45), direction: .away),
            GazePlanner.Run(range: FrameRange(start: 90, end: 105), direction: .away),
            GazePlanner.Run(range: FrameRange(start: 105, end: 112), direction: .noFace),
        ])
    }
}
