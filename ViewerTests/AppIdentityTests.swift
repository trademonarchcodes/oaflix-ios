import XCTest
@testable import OAFLIX

final class AppIdentityTests: XCTestCase {
    func testViewerUsesOAFLIXNameAndExistingIdentifier() {
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String, "OAFLIX")
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String, "OAFLIX")
        XCTAssertEqual(Bundle.main.bundleIdentifier, "com.devlyon.oaflix.ios")
    }
}
