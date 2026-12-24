import XCTest
@testable import AppSafetyCore

final class RecoveryURLTests: XCTestCase {
    func testOnlyExactRecoveryRouteIsAccepted() throws {
        for value in ["swissknife://recovery", "swissknife://recovery/", "SWISSKNIFE://RECOVERY"] {
            XCTAssertTrue(RecoveryURL.matches(try XCTUnwrap(URL(string: value))), value)
        }
        for value in ["https://recovery", "swissknife://other", "swissknife://recovery/delete",
                      "swissknife://recovery?path=/var/mobile", "swissknife://recovery#command",
                      "swissknife://user@recovery", "swissknife://recovery:123"] {
            XCTAssertFalse(RecoveryURL.matches(try XCTUnwrap(URL(string: value))), value)
        }
    }
}
