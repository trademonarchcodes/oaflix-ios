import XCTest
@testable import OAFLIX

final class TimelineTests: XCTestCase {
    let segments = [Segment(kind: .brand, duration: 5), Segment(kind: .creator, duration: 10), Segment(kind: .feature, duration: 100)]
    func testTotalAndPosition() {
        XCTAssertEqual(PlaybackTimeline.total(segments), 115)
        XCTAssertEqual(PlaybackTimeline.position(segments, Cursor(kind: .feature, seconds: 4.5)), 19.5)
        XCTAssertEqual(PlaybackTimeline.target(segments, 5), Cursor(kind: .creator, seconds: 0))
        XCTAssertEqual(PlaybackTimeline.target(segments, 15), Cursor(kind: .feature, seconds: 0))
    }
    func testRoundTrip() {
        for offset in [0.0, 1.25, 5.0, 10.75, 15, 32.25, 115] {
            XCTAssertEqual(PlaybackTimeline.target(segments, offset).flatMap { PlaybackTimeline.position(segments, $0) }, offset)
        }
    }
    func testUnresolvedDuration() {
        XCTAssertNil(PlaybackTimeline.target([Segment(kind: .brand, duration: 0)], 0))
        XCTAssertNil(PlaybackTimeline.total([Segment(kind: .feature, duration: .infinity)]))
    }
    func testSubtitleParser() {
        let cues = Cue.parse("WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nHello\n\n2\n00:00:04,100 --> 00:00:06,000\n<i>World</i>")
        XCTAssertEqual(cues.count, 2)
        XCTAssertEqual(cues.last?.text, "World")
        XCTAssertEqual(cues.last?.start, 4.1)
    }
}
