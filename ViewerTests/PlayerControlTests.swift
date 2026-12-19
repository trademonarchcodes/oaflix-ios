import XCTest
@testable import OAFLIX

final class PlayerControlTests: XCTestCase {
    func testViewerDeclaresLandscapeSupport() {
        let orientations = Bundle.main.object(forInfoDictionaryKey: "UISupportedInterfaceOrientations~iphone") as? [String]
            ?? Bundle.main.object(forInfoDictionaryKey: "UISupportedInterfaceOrientations") as? [String] ?? []
        XCTAssertTrue(orientations.contains("UIInterfaceOrientationPortrait"))
        XCTAssertTrue(orientations.contains("UIInterfaceOrientationLandscapeLeft"))
        XCTAssertTrue(orientations.contains("UIInterfaceOrientationLandscapeRight"))
    }
    func testQualityUsesPublishedRenditionsAndKeepsDefault() throws {
        let title = try JSONDecoder().decode(Title.self, from: Data("""
        {"id":"fixture","title":"Fixture","video_path":"original.mp4","playback_sources":[
          {"path":"1080.mp4","height":1080,"default":true},
          {"path":"360.mp4","height":360},
          {"path":"480.mp4","height":480},
          {"path":"720.mp4","height":720}]}
        """.utf8))
        XCTAssertEqual(title.source(quality: .auto), "1080.mp4")
        XCTAssertEqual(title.source(quality: .dataSaver), "360.mp4")
        XCTAssertEqual(title.source(quality: .standard), "480.mp4")
        XCTAssertEqual(title.source(quality: .high), "1080.mp4")
        XCTAssertEqual(title.source(quality: .dataSaver, audio: AudioTrack(path: "dub.mp4", label: "Dub", language: "fr")), "dub.mp4")
        XCTAssertEqual(PlayerQuality.dataSaver.peakBitRate, 1_000_000)
    }
    func testQualityFallsBackToLowestPublishedOrOriginal() throws {
        let title = try JSONDecoder().decode(Title.self, from: Data("""
        {"id":"fixture","title":"Fixture","video_path":"original.mp4","playback_sources":[{"path":"720.mp4","height":720}]}
        """.utf8))
        XCTAssertEqual(title.source(quality: .dataSaver), "720.mp4")
        let original = try JSONDecoder().decode(Title.self, from: Data("""
        {"id":"original","title":"Original","video_path":"original.mp4"}
        """.utf8))
        XCTAssertEqual(original.source(quality: .high), "original.mp4")
    }
    func testSkipIntroRespectsSegmentAndEmbeddedBounds() {
        XCTAssertNil(PlaybackTimeline.skipTarget(kind: .brand, duration: 5, position: 1, introStart: nil, introEnd: nil))
        XCTAssertEqual(PlaybackTimeline.skipTarget(kind: .creator, duration: 10, position: 2, introStart: nil, introEnd: nil),
                       Cursor(kind: .feature, seconds: 0))
        XCTAssertNil(PlaybackTimeline.skipTarget(kind: .feature, duration: 100, position: 5, introStart: 10, introEnd: 20))
        XCTAssertEqual(PlaybackTimeline.skipTarget(kind: .feature, duration: 100, position: 10, introStart: 10, introEnd: 20),
                       Cursor(kind: .feature, seconds: 20))
        XCTAssertNil(PlaybackTimeline.skipTarget(kind: .feature, duration: 100, position: 20, introStart: 10, introEnd: 20))
        XCTAssertNil(PlaybackTimeline.skipTarget(kind: .feature, duration: 100, position: 10, introStart: 0, introEnd: 120))
    }
    func testAutomaticSubtitlesPreferLanguageAndFallback() {
        let english = SubtitleTrack(path: "en.vtt", label: "English", language: "en")
        let french = SubtitleTrack(path: "fr.vtt", label: "French", language: "fr")
        XCTAssertEqual(PlaybackSubtitlePolicy.automatic([english, french], languages: ["fr-FR"]), french)
        XCTAssertEqual(PlaybackSubtitlePolicy.automatic([english, french], languages: ["ig-NG"]), english)
        XCTAssertNil(PlaybackSubtitlePolicy.automatic([], languages: ["en"]))
    }
    func testDecodesPublishedControls() throws {
        let title = try JSONDecoder().decode(Title.self, from: Data("""
        {"id":"movie","title":"Movie","intro_start_seconds":10,"intro_end_seconds":30,
         "audio_tracks":[{"path":"dub.mp4","label":"French","language":"fr"}],
         "content_warnings":["Strong language"]}
        """.utf8))
        XCTAssertEqual(title.intro_start_seconds, 10)
        XCTAssertEqual(title.intro_end_seconds, 30)
        XCTAssertEqual(title.audio_tracks?.first?.displayLabel, "French")
        XCTAssertEqual(title.content_warnings, ["Strong language"])
    }
}
