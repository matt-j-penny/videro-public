import AVFoundation
import Foundation
import Vision

/// Head orientation relative to the camera, in degrees. 0, 0 faces straight into the lens.
struct HeadPose: Equatable, Sendable {
    let yaw: Double
    let pitch: Double

    func distance(to other: HeadPose) -> Double {
        ((yaw - other.yaw) * (yaw - other.yaw) + (pitch - other.pitch) * (pitch - other.pitch)).squareRoot()
    }
}

enum HeadPoseSamplerError: LocalizedError {
    case noVideoTrack(String)

    var errorDescription: String? {
        switch self {
        case .noVideoTrack(let name): "No video track in \(name)."
        }
    }
}

enum HeadPoseSampler {
    private static let maximumSize = CGSize(width: 640, height: 640)

    /// The largest face's pose at each source time, nil where no face is found. Results follow `sourceSeconds` order.
    @concurrent
    static func poses(url: URL, sourceSeconds: [Double], tolerance: Double) async throws -> [HeadPose?] {
        guard !sourceSeconds.isEmpty else { return [] }
        let asset = AVURLAsset(url: url)
        guard try await !asset.loadTracks(withMediaType: .video).isEmpty else {
            throw HeadPoseSamplerError.noVideoTrack(url.lastPathComponent)
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = maximumSize
        let toleranceTime = CMTime(seconds: max(0, tolerance), preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = toleranceTime
        generator.requestedTimeToleranceAfter = toleranceTime

        let times = sourceSeconds.map { CMTime(seconds: $0, preferredTimescale: 600) }
        var poseByTime: [CMTimeValue: HeadPose] = [:]
        for await result in generator.images(for: times) {
            try Task.checkCancellation()
            guard case .success(let requested, let image, _) = result else { continue }
            if let pose = try pose(in: image) {
                poseByTime[requested.convertScale(600, method: .roundHalfAwayFromZero).value] = pose
            }
        }
        return times.map { poseByTime[$0.value] }
    }

    private static func pose(in image: CGImage) throws -> HeadPose? {
        let request = VNDetectFaceRectanglesRequest()
        request.revision = VNDetectFaceRectanglesRequestRevision3
        try VNImageRequestHandler(cgImage: image).perform([request])
        let largest = request.results?.max {
            $0.boundingBox.width * $0.boundingBox.height < $1.boundingBox.width * $1.boundingBox.height
        }
        guard let yaw = largest?.yaw?.doubleValue, let pitch = largest?.pitch?.doubleValue else { return nil }
        return HeadPose(yaw: yaw * 180 / .pi, pitch: pitch * 180 / .pi)
    }
}
