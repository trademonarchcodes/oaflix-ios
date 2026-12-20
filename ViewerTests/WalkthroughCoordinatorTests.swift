import XCTest
@testable import OAFLIX

final class WalkthroughCoordinatorTests: XCTestCase {
    @MainActor func testAccountRoleUpdateAndReplay() {
        let suite = "walkthrough-tests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let steps: [WalkthroughStep] = [.init("one", "done")]
        let first = WalkthroughCoordinator(account: "a", role: "viewer", steps: steps, skippable: true, defaults: defaults)
        first.advance()
        XCTAssertEqual(first.current?.id, "one")
        first.record("done", step:"one")
        first.advance()
        XCTAssertNil(first.current)
        let updated = WalkthroughCoordinator(account:"a", role:"viewer", steps:steps + [.init("new", "done")], skippable:true, defaults:defaults)
        XCTAssertEqual(updated.current?.id, "new")
        let separate = WalkthroughCoordinator(account:"b", role:"viewer", steps:steps, skippable:true, defaults:defaults)
        XCTAssertEqual(separate.current?.id, "one")
        let otherRole = WalkthroughCoordinator(account:"a", role:"admin", steps:steps, skippable:true, defaults:defaults)
        XCTAssertEqual(otherRole.current?.id, "one")
        updated.replay()
        XCTAssertEqual(updated.current?.id, "one")
    }

    @MainActor func testMandatoryCannotSkipAndTransientEvidenceDoesNotSurviveRestart() {
        let suite = "walkthrough-tests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let steps = [WalkthroughStep("sample", "inspected", "saved")]
        let guide = WalkthroughCoordinator(account:"a", role:"analyst", steps:steps, skippable:false, defaults:defaults)
        guide.record("inspected", step:"sample")
        XCTAssertFalse(guide.complete)
        guide.skip()
        XCTAssertEqual(guide.current?.id, "sample")
        let resumed = WalkthroughCoordinator(account:"a", role:"analyst", steps:steps, skippable:false, defaults:defaults)
        resumed.record("saved", step:"sample")
        XCTAssertFalse(resumed.complete)
    }
}
