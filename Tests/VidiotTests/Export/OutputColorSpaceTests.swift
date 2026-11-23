import AVFoundation
import Foundation
import Testing
@testable import Vidiot

@Suite("Output colour space")
struct OutputColorSpaceTests {
    @Test func timelinesDefaultToRec709AndSaveTheirSetting() throws {
        var timeline = Fixtures.timeline()
        #expect(timeline.outputColorSpace == .rec709)
        timeline.outputColorSpace = .rec2100PQ
        let decoded = try JSONDecoder().decode(Timeline.self, from: JSONEncoder().encode(timeline))
        #expect(decoded.outputColorSpace == .rec2100PQ)
    }

    @Test func timelinesSavedWithoutTheSettingOrWithAnUnknownOneAreRec709() throws {
        let plain = #"{"fps":30,"width":1920,"height":1080,"tracks":[]}"#
        #expect(try JSONDecoder().decode(Timeline.self, from: Data(plain.utf8)).outputColorSpace == .rec709)
        let unknown = #"{"fps":30,"width":1920,"height":1080,"tracks":[],"outputColorSpace":"somethingNew"}"#
        #expect(try JSONDecoder().decode(Timeline.self, from: Data(unknown.utf8)).outputColorSpace == .rec709)
        let named = #"{"fps":30,"width":1920,"height":1080,"tracks":[],"outputColorSpace":"rec709"}"#
        #expect(try JSONDecoder().decode(Timeline.self, from: Data(named.utf8)).outputColorSpace == .rec709)
    }

    @Test func onlyHDRSettingsChangeTheEncode() {
        #expect(OutputColorSpace.rec709.hdrTransfer == nil)
        #expect(OutputColorSpace.rec2100HLG.hdrTransfer == .hlg)
        #expect(OutputColorSpace.rec2100PQ.hdrTransfer == .pq)
        let pq = HDRVideoExporter.colorProperties(.pq)
        #expect(pq[AVVideoTransferFunctionKey] as? String == AVVideoTransferFunction_SMPTE_ST_2084_PQ)
        #expect(pq[AVVideoColorPrimariesKey] as? String == AVVideoColorPrimaries_ITU_R_2020)
    }
}
