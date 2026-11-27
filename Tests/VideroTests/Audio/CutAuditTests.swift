import Testing
@testable import Videro

@Suite("Cut audit")
struct CutAuditTests {
    private static func levels(_ pattern: [(Float, Int)]) -> [CutAudit.Frame] {
        pattern.flatMap { level, count in Array(repeating: CutAudit.Frame.level(level), count: count) }
    }

    @Test func flagsEachEditPointByItsLoudSide() throws {
        let frames = Self.levels([(0, 10), (1, 10), (0, 10)])
        let report = try #require(CutAudit.audit(frames: frames, cutFrames: [5, 10, 15, 20], minimumPauseFrames: 100))
        #expect(report.loudCuts == [
            CutAudit.LoudCut(frame: 10, side: .after),
            CutAudit.LoudCut(frame: 15, side: .both),
            CutAudit.LoudCut(frame: 20, side: .before),
        ])
    }

    @Test func reportsQuietRunsAtLeastTheMinimumPause() throws {
        let frames = Self.levels([(1, 5), (0, 4), (1, 5), (0, 2)])
            + [.gap, .gap]
            + Self.levels([(1, 5), (0, 3)])
        let report = try #require(CutAudit.audit(frames: frames, cutFrames: [], minimumPauseFrames: 4))
        #expect(report.pauses == [FrameRange(start: 5, end: 9), FrameRange(start: 14, end: 18)])
    }

    @Test func unreadableAudioNeverCountsAsAPause() throws {
        let frames = Self.levels([(1, 5), (0, 2)]) + [.unmeasured] + Self.levels([(0, 2), (1, 5)])
        let report = try #require(CutAudit.audit(frames: frames, cutFrames: [], minimumPauseFrames: 4))
        #expect(report.pauses.isEmpty)
    }

    @Test func flatAudioCannotBeAudited() {
        #expect(CutAudit.audit(frames: Self.levels([(0.5, 30)]), cutFrames: [10], minimumPauseFrames: 4) == nil)
    }
}
