import AVFoundation
import Foundation
import MCP
import Testing
@testable import Videro

@Suite("MCP check_cuts", .serialized)
@MainActor
struct MCPCheckCutsTests {
    @Test func reportsClippedCutAndMissedPauseAcrossMCPBoundary() async throws {
        let directory = try await Self.writeToneSilenceTone()
        let audioURL = directory.appendingPathComponent("dialogue.wav")
        // Source: tone 0–1s, silence 1–2s, tone 2–3s. A keeps 0.5s of the silence; B starts mid-tone.
        let first = Fixtures.clip(id: "a", mediaRef: "dialogue", mediaType: .audio, start: 0, duration: 45, trimEnd: 45)
        let second = Fixtures.clip(id: "b", mediaRef: "dialogue", mediaType: .audio, start: 45, duration: 15, trimStart: 75)
        let harness = ToolHarness(timeline: Fixtures.timeline(tracks: [Fixtures.audioTrack(clips: [first, second])]))
        harness.editor.mediaAssets.append(MediaAsset(id: "dialogue", url: audioURL, type: .audio, name: "dialogue", duration: 3))
        harness.editor.mediaManifest.entries.append(MediaManifestEntry(
            id: "dialogue", name: "dialogue", type: .audio, source: .external(absolutePath: audioURL.path), duration: 3
        ))

        let server = Server(name: "check-cuts-test", version: "1.0.0", capabilities: .init(tools: .init(listChanged: false)))
        await MCPService.registerTools(on: server, executor: harness.executor)
        let transports = await InMemoryTransport.createConnectedPair()
        let client = Client(name: "check-cuts-test", version: "1.0.0")
        try await server.start(transport: transports.server)
        do {
            _ = try await client.connect(transport: transports.client)
            let (tools, _) = try await client.listTools()
            let tool = try #require(tools.first { $0.name == "check_cuts" })
            let properties = try #require(tool.inputSchema.objectValue?["properties"]?.objectValue)
            #expect(Set(properties.keys) == ["trackIndex", "minimumPauseSeconds"])

            let result = try await client.callTool(name: "check_cuts", arguments: ["minimumPauseSeconds": .double(0.25)])
            #expect(result.isError != true)
            guard case .text(let text, _, _) = result.content.first else { throw CocoaError(.coderReadCorrupt) }
            let json = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            #expect(json["status"] as? String == "issues")
            #expect(json["cutsChecked"] as? Int == 1)
            let loudCuts = try #require(json["loudCuts"] as? [[String: Any]])
            #expect(loudCuts.count == 1)
            #expect(loudCuts.first?["frame"] as? Int == 45)
            #expect(loudCuts.first?["side"] as? String == "after")
            let pauses = try #require(json["longPauses"] as? [[String: Any]])
            #expect(pauses.count == 1)
            #expect((30...31).contains(try #require(pauses.first?["startFrame"] as? Int)))
            #expect(pauses.first?["endFrame"] as? Int == 45)
            #expect(harness.editor.timeline.tracks[0].clips.map(\.id) == ["a", "b"])

            let invalid = try await client.callTool(name: "check_cuts", arguments: ["minimumPauseSeconds": .double(5)])
            #expect(invalid.isError == true)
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

    @Test func rejectsVideoTrackAndUnreadableAudio() async throws {
        let video = Track(type: .video, clips: [Fixtures.clip(start: 0, duration: 30)])
        let audio = Fixtures.audioTrack(clips: [Fixtures.clip(mediaRef: "missing", mediaType: .audio, start: 0, duration: 30)])
        let harness = ToolHarness(timeline: Fixtures.timeline(tracks: [video, audio]))
        #expect(await harness.runRaw("check_cuts", args: ["trackIndex": 0]).isError)
        let unreadable = await harness.runRaw("check_cuts")
        #expect(unreadable.isError)
        #expect(ToolHarness.textOf(unreadable).contains("could not be read"))
    }

    @concurrent
    private static func writeToneSilenceTone() async throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("check-cuts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let sampleRate = 16_000.0
        let count = Int(sampleRate * 3)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)))
        buffer.frameLength = AVAudioFrameCount(count)
        let samples = try #require(buffer.floatChannelData?[0])
        for i in 0..<count {
            let seconds = Double(i) / sampleRate
            samples[i] = (1..<2).contains(seconds) ? 0 : Float(sin(2 * .pi * 220 * seconds) * 0.5)
        }
        let file = try AVAudioFile(forWriting: directory.appendingPathComponent("dialogue.wav"), settings: format.settings)
        try file.write(from: buffer)
        return directory
    }

    @concurrent
    private static func remove(_ directory: URL) async {
        try? FileManager.default.removeItem(at: directory)
    }
}
