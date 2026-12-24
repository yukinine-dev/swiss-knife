import XCTest
@testable import SafePreviewCore

final class SyntheticHarnessTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    func testSaveAndReopenThroughSameHarnessMethodsAsUI() throws {
        let first = try SyntheticHarness(root: root)
        XCTAssertEqual(try first.createOrReopen().width, 390)
        XCTAssertEqual(try first.save(width: 440, height: 900).width, 440)
        let reopened = try SyntheticHarness(root: root)
        XCTAssertEqual(try reopened.createOrReopen().height, 900)
        XCTAssertThrowsError(try reopened.save(width: 0, height: 900))
        XCTAssertEqual(try reopened.reopen().width, 440)
    }

    func testAllFaultButtonsUseSyntheticCasesAndLeaveSavedSampleUnchanged() throws {
        let harness = try SyntheticHarness(root: root)
        let original = try harness.createOrReopen()
        for result in [
            try harness.testInsufficientSpace(), try harness.testInterruptedSave(),
            try harness.testDamagedAsset(), try harness.testMissingAsset(),
            try harness.testReadbackFailure(), try harness.testLocalStartupJournal()
        ] {
            XCTAssertTrue(result.hasPrefix("PASS:"), result)
            XCTAssertEqual(try harness.reopen(), original)
        }
        let cases = root.appendingPathComponent("SyntheticCases")
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: cases.path).isEmpty)
    }
}
