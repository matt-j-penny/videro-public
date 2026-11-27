import AVFoundation
import Foundation
import MCP
import Testing
@testable import Videro

@Suite("MCP analyze_gaze", .serialized)
@MainActor
struct MCPAnalyzeGazeTests {
    @Test func refusesCalibrationWithoutAFaceAcrossMCPBoundary() async throws {
        let directory = try await Self.writeGrayVideo(seconds: 2)
        let url = directory.appendingPathComponent("webcam.mov")
        let webcam = Fixtures.clip(id: "cam", mediaRef: "webcam", start: 0, duration: 60)
        let harness = ToolHarness(timeline: Fixtures.timeline(tracks: [Track(type: .video, clips: [webcam])]))
        harness.editor.mediaAssets.append(MediaAsset(id: "webcam", url: url, type: .video, name: "webcam", duration: 2))
        harness.editor.mediaManifest.entries.append(MediaManifestEntry(
            id: "webcam", name: "webcam", type: .video, source: .external(absolutePath: url.path), duration: 2
        ))

        let server = Server(name: "gaze-test", version: "1.0.0", capabilities: .init(tools: .init(listChanged: false)))
        await MCPService.registerTools(on: server, executor: harness.executor)
        let transports = await InMemoryTransport.createConnectedPair()
        let client = Client(name: "gaze-test", version: "1.0.0")
        try await server.start(transport: transports.server)
        do {
            _ = try await client.connect(transport: transports.client)
            let tool = try #require(try await client.listTools().tools.first { $0.name == "analyze_gaze" })
            let properties = try #require(tool.inputSchema.objectValue?["properties"]?.objectValue)
            #expect(Set(properties.keys) == ["trackIndex", "startFrame", "endFrame", "cameraFrames", "screenFrames", "minimumSeconds"])

            let result = try await client.callTool(name: "analyze_gaze", arguments: [
                "trackIndex": .int(0),
                "cameraFrames": .array([.int(0), .int(30)]),
                "screenFrames": .array([.int(30), .int(60)]),
            ])
            #expect(result.isError == true)
            guard case .text(let text, _, _) = result.content.first else { throw CocoaError(.coderReadCorrupt) }
            #expect(text.contains("no face found in cameraFrames"))
        } catch {
            await server.stop()
            await client.disconnect()
            await Self.remove(directory)
            throw error
        }
        await server.stop()
        await client.disconnect()
        await Self.remove(directory)
    }

    @Test(arguments: [
        #"{}"#,
        #"{"trackIndex": 1}"#,
        #"{"trackIndex": 0}"#,
        #"{"trackIndex": 0, "screenFrames": [0, 30]}"#,
        #"{"trackIndex": 0, "cameraFrames": [30, 10]}"#,
        #"{"trackIndex": 0, "cameraFrames": [0, 15], "screenFrames": [15, 30], "endFrame": 500}"#,
        #"{"trackIndex": 0, "cameraFrames": [0, 15], "screenFrames": [15, 30], "minimumSeconds": 0.5}"#,
    ])
    func rejectsInvalidRequests(json: String) async throws {
        let args = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let video = Track(type: .video, clips: [Fixtures.clip(start: 0, duration: 60)])
        let audio = Fixtures.audioTrack(clips: [Fixtures.clip(mediaType: .audio, start: 0, duration: 60)])
        let harness = ToolHarness(timeline: Fixtures.timeline(tracks: [video, audio]))
        #expect(await harness.runRaw("analyze_gaze", args: args).isError)
    }

    @concurrent
    private static func writeGrayVideo(seconds: Int) async throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("analyze-gaze-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let writer = try AVAssetWriter(outputURL: directory.appendingPathComponent("webcam.mov"), fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 180,
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<(seconds * 30) {
            while !input.isReadyForMoreMediaData { await Task.yield() }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try #require(adaptor.pixelBufferPool), &buffer)
            let pixels = try #require(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            memset(CVPixelBufferGetBaseAddress(pixels), 128, CVPixelBufferGetDataSize(pixels))
            CVPixelBufferUnlockBaseAddress(pixels, [])
            adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
        }
        input.markAsFinished()
        await writer.finishWriting()
        return directory
    }

    @concurrent
    private static func remove(_ directory: URL) async {
        try? FileManager.default.removeItem(at: directory)
    }
}
