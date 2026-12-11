import CoreMedia
import Testing
@testable import Videro

@Suite("Screen frame clock")
struct ScreenFrameClockTests {
    private let clock = ScreenFrameClock(origin: CMTime(value: 1_000_000, timescale: 1_000_000_000), framesPerSecond: 60)

    private func capture(_ seconds: Double) -> CMTime {
        clock.origin + CMTime(seconds: seconds, preferredTimescale: 1_000_000_000)
    }

    @Test(arguments: [
        (0.0, 0), (0.008, 0), (0.0084, 1), (0.016, 1), (0.0175, 1), (1.0, 60), (435.0, 26_100),
    ] as [(Double, Int64)])
    func capturedFramesTakeTheNearestSlot(seconds: Double, slot: Int64) {
        #expect(clock.nearestIndex(at: capture(seconds)) == slot)
    }

    @Test(arguments: [(0.0, 0), (0.016, 0), (0.0167, 1), (2.5, 150)] as [(Double, Int64)])
    func repeatsFillOnlySlotsThatHaveStarted(seconds: Double, slot: Int64) {
        #expect(clock.lastIndex(through: capture(seconds)) == slot)
    }

    @Test func slotsAreOneFrameApartOnTheHostClock() {
        #expect(clock.time(at: 0) == clock.origin)
        #expect(clock.time(at: 60) - clock.time(at: 0) == CMTime(value: 1, timescale: 1))
        #expect(abs((clock.time(at: 1) - clock.time(at: 0)).seconds - 1.0 / 60) < 1e-9)
    }
}
