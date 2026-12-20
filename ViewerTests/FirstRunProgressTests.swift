import XCTest
@testable import OAFLIX

final class FirstRunProgressTests: XCTestCase {
    func testStagesAreSequential() {
        var p = FirstRunProgress()
        XCTAssertFalse(p.advance())
        p.xOpened = true
        XCTAssertTrue(p.advance())
        XCTAssertFalse(p.advance())
        p.permissionsReviewed = true
        XCTAssertTrue(p.advance())
        p.settingsReviewed = true
        XCTAssertTrue(p.advance())
        XCTAssertFalse(p.advance())
        XCTAssertFalse(p.tutorialFinished())
        XCTAssertTrue(p.startTutorial())
        XCTAssertFalse(p.blocksApp)
        XCTAssertTrue(p.tutorialFinished())
        XCTAssertTrue(p.blocksApp)
        XCTAssertTrue(p.advance())
        XCTAssertTrue(p.finished)
        XCTAssertFalse(p.advance())
    }

    @MainActor func testProgressPersistsAndSeparatesAccounts() {
        let name = "FirstRunProgressTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let first = FirstRunSession(account: "a", role: "viewer", defaults: defaults)
        first.update { $0.xOpened = true; _ = $0.advance() }
        XCTAssertEqual(FirstRunSession(account: "a", role: "viewer", defaults: defaults).progress.stage, 2)
        XCTAssertEqual(FirstRunSession(account: "b", role: "viewer", defaults: defaults).progress.stage, 1)
        XCTAssertEqual(FirstRunSession(account: "a", role: "studio.creator", defaults: defaults).progress.stage, 1)
        defaults.set(Data(), forKey: "oaflix.walkthrough.v2.viewer.existing")
        XCTAssertTrue(FirstRunSession(account: "existing", role: "viewer", defaults: defaults).progress.finished)
    }
}
