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
    func testNextEpisodeIsAvailableAndInSeriesOrder() {
        let json = """
        [{"id":"series","title":"Series","content_type":"series","is_published":true,"moderation_status":"approved"},
         {"id":"e3","title":"Episode 3","content_type":"episode","parent_content_id":"series","season_number":1,"episode_number":3,"is_published":true,"moderation_status":"approved"},
         {"id":"e1","title":"Episode 1","content_type":"episode","parent_content_id":"series","season_number":1,"episode_number":1,"is_published":true,"moderation_status":"approved"},
         {"id":"e2","title":"Episode 2","content_type":"episode","parent_content_id":"series","season_number":1,"episode_number":2,"is_published":true,"moderation_status":"pending"}]
        """
        let titles = try! JSONDecoder().decode([Title].self, from: Data(json.utf8))
        let catalog = Catalog(titles: titles)
        XCTAssertEqual(catalog.nextEpisode(after: titles[2])?.id, "e3")
        XCTAssertNil(catalog.nextEpisode(after: titles[1]))
        XCTAssertNil(catalog.nextEpisode(after: titles[0]))
    }
    func testNextCountdownOnlyDuringFeature() {
        XCTAssertNil(PlaybackTimeline.nextHint(kind: .brand, duration: 5, position: 1))
        XCTAssertNil(PlaybackTimeline.nextHint(kind: .creator, duration: 10, position: 9))
        XCTAssertNil(PlaybackTimeline.nextHint(kind: .feature, duration: 100, position: 94.9))
        XCTAssertEqual(PlaybackTimeline.nextHint(kind: .feature, duration: 100, position: 95), 5)
        XCTAssertEqual(PlaybackTimeline.nextHint(kind: .feature, duration: 100, position: 99.5), 1)
        XCTAssertNil(PlaybackTimeline.nextHint(kind: .feature, duration: 100, position: 100))
    }
    func testSubtitleParser() {
        let cues = Cue.parse("WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nHello\n\n2\n00:00:04,100 --> 00:00:06,000\n<i>World</i>")
        XCTAssertEqual(cues.count, 2)
        XCTAssertEqual(cues.last?.text, "World")
        XCTAssertEqual(cues.last?.start, 4.1)
    }
}
