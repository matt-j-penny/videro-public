import CoreGraphics
import Foundation
import Testing
@testable import VideroCore

@Suite("RecordedClick")
struct RecordedClickTests {
    @Test func clicksArePlacedOnTheRecordedAreaFromItsTopLeft() {
        let display = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        #expect(RecordedClick.normalized(CGPoint(x: 1440 + 480, y: 810), in: display) == CGPoint(x: 0.25, y: 0.75))
        #expect(RecordedClick.normalized(CGPoint(x: 100, y: 100), in: display) == nil)
    }

    @Test func inspectMediaListsOnlyClicksInTheWindow() {
        let clicks = [
            RecordedClick(seconds: 1, x: 0.1, y: 0.2, button: .left, count: 1),
            RecordedClick(seconds: 5, x: 0.5, y: 0.5, button: .left, count: 2),
        ]
        let objects = RecordedClick.agentObjects(clicks, in: 4...10)
        #expect(objects.count == 1)
        #expect(objects.first?["count"] as? Int == 2)
    }

    @Test func mediaFromBeforeClicksDecodesWithNone() throws {
        let entry = try JSONDecoder().decode(MediaManifestEntry.self, from: Data(
            #"{"id": "m", "name": "Take", "type": "video", "source": {"project": {"relativePath": "a.mov"}}, "duration": 3}"#.utf8
        ))
        #expect(entry.clicks == nil)
    }
}
