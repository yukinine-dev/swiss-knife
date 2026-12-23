import XCTest
@testable import AppSafetyCore

final class DisplayChangeAdmissionTests: XCTestCase {
    func testUnvalidatedDisplayChangeCannotReachMutation() {
        var mutated = false
        XCTAssertFalse(DisplayChangeAdmission.isAvailable)
        XCTAssertThrowsError(try {
            try DisplayChangeAdmission.requireIndependentRecovery()
            mutated = true
        }()) { error in
            XCTAssertEqual(error as? DisplayChangeAdmission.Failure, .independentRecoveryUnavailable)
        }
        XCTAssertFalse(mutated)
    }
}
