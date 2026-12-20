import XCTest
@testable import OAFLIX
final class WalkthroughProgressTests: XCTestCase {
    func testRequiresAllEventsAndRejectsWrongStep() {
        var progress = WalkthroughProgress(steps: [.init("play","playing","seek")], skippable: false)
        XCTAssertFalse(progress.advance())
        XCTAssertFalse(progress.record(stepID: "other", successfulAction: "playing"))
        XCTAssertFalse(progress.record(stepID: "play", successfulAction: "tap"))
        XCTAssertTrue(progress.record(stepID: "play", successfulAction: "playing"))
        XCTAssertFalse(progress.canContinue)
        XCTAssertTrue(progress.record(stepID: "play", successfulAction: "seek"))
        XCTAssertTrue(progress.advance())
        XCTAssertNil(progress.current)
    }
    func testUpdatesAndSkipRules() {
        let steps: [WalkthroughStep] = [.init("old","done"), .init("new","done")]
        var p = WalkthroughProgress(steps: steps, skippable: false, snapshot: .init(completed: ["old"], skipped: ["new"]))
        XCTAssertEqual(p.current?.id,"new")
        XCTAssertFalse(p.skipRemaining())
        var optional = WalkthroughProgress(steps: steps, skippable: true, snapshot: .init(completed: ["old"]))
        XCTAssertTrue(optional.skipRemaining())
        XCTAssertNil(optional.current)
        optional.replay()
        XCTAssertEqual(optional.current?.id,"old")
    }
}
