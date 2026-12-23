import XCTest
@testable import AppSafetyCore

final class DisplayChangeAdmissionTests: XCTestCase {
    func testEveryUnvalidatedDisplayOperationCannotReachSystemAccess() {
        XCTAssertFalse(DisplayChangeAdmission.isAvailable)
        for operation in DisplayChangeAdmission.Operation.allCases {
            var reachedSystem = false
            XCTAssertThrowsError(try {
                try DisplayChangeAdmission.requireIndependentRecovery(operation)
                reachedSystem = true
            }()) { error in
                XCTAssertEqual(error as? DisplayChangeAdmission.Failure, .independentRecoveryUnavailable)
            }
            XCTAssertFalse(reachedSystem, "\(operation) must remain closed")
        }
    }

    func testDefaultAdmissionCannotBeBypassedByRetry() {
        for _ in 0..<3 {
            XCTAssertThrowsError(try DisplayChangeAdmission.requireIndependentRecovery())
        }
    }
}
