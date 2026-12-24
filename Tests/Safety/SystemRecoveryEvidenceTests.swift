import XCTest
@testable import AppSafetyCore

final class SystemRecoveryEvidenceTests: XCTestCase {
    private let configuration = SystemRecoveryConfiguration(feature: "display", model: "test-model",
        osBuild: "test-build", applicationMethod: "test-writer", recoveryMethod: "test-service")

    private func evidence(configuration: SystemRecoveryConfiguration? = nil,
                          scenarios: Set<SystemRecoveryEvidence.Scenario> = Set(SystemRecoveryEvidence.Scenario.allCases),
                          independent: Bool = true, earlyBoot: Bool = true,
                          report: String = "https://example.com/synthetic-test-only") -> SystemRecoveryEvidence {
        SystemRecoveryEvidence(configuration: configuration ?? self.configuration, reportURL: URL(string: report)!,
            testedAt: Date(timeIntervalSince1970: 100), passedScenarios: scenarios,
            independentRecoveryVerified: independent, earlyBootRecoveryVerified: earlyBoot)
    }

    func testShippedMatrixIsEmptyAndCannotOpenDisplayAdmission() {
        XCTAssertTrue(SystemRecoveryMatrix.reviewed.isEmpty)
        XCTAssertNil(SystemRecoveryMatrix.evidence(for: configuration))
        XCTAssertFalse(DisplayChangeAdmission.isAvailable)
    }

    func testCompleteExactEvidenceIsNecessary() {
        let result = evidence()
        XCTAssertEqual(SystemRecoveryMatrix.evidence(for: configuration, in: [result]), result)
        for field in 0..<5 {
            var values = ["display", "test-model", "test-build", "test-writer", "test-service"]
            values[field] += "-different"
            let other = SystemRecoveryConfiguration(feature: values[0], model: values[1], osBuild: values[2],
                applicationMethod: values[3], recoveryMethod: values[4])
            XCTAssertNil(SystemRecoveryMatrix.evidence(for: other, in: [result]))
        }
    }

    func testEachMissingFaultScenarioDeniesEvidence() {
        for scenario in SystemRecoveryEvidence.Scenario.allCases {
            var scenarios = Set(SystemRecoveryEvidence.Scenario.allCases)
            scenarios.remove(scenario)
            XCTAssertNil(SystemRecoveryMatrix.evidence(for: configuration, in: [evidence(scenarios: scenarios)]))
        }
    }

    func testMissingIndependentOrEarlyBootRecoveryDeniesEvidence() {
        XCTAssertFalse(evidence(independent: false).isComplete)
        XCTAssertFalse(evidence(earlyBoot: false).isComplete)
    }

    func testAmbiguousRowsAndNonReportsAreRejected() {
        XCTAssertNil(SystemRecoveryMatrix.evidence(for: configuration, in: [evidence(), evidence()]))
        for report in ["file:///tmp/report", "http://example.com/report", "https://user:secret@example.com/report"] {
            XCTAssertFalse(evidence(report: report).isComplete)
        }
        let invalid = SystemRecoveryConfiguration(feature: "display", model: "", osBuild: "test-build",
            applicationMethod: "test-writer", recoveryMethod: "test-service")
        XCTAssertFalse(evidence(configuration: invalid).isComplete)
    }
}
