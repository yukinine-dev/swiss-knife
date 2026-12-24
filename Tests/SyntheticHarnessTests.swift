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
            try harness.testReadbackFailure(), try harness.testLocalStartupJournal(),
            try harness.testStaleEditor(), try harness.testSameSizeImageSubstitution(), try harness.testLegacyDraft()
        ] {
            XCTAssertTrue(result.hasPrefix("PASS:"), result)
            XCTAssertEqual(try harness.reopen(), original)
        }
        let cases = root.appendingPathComponent("SyntheticCases")
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: cases.path).isEmpty)
    }

    func testV2LeavesExistingV1SyntheticBytesUntouched() throws {
        let v1 = root.appendingPathComponent("SyntheticDraft", isDirectory: true)
        try FileManager.default.createDirectory(at: v1, withIntermediateDirectories: true)
        let oldProject = v1.appendingPathComponent("project.json")
        let oldImage = v1.appendingPathComponent("D7F9B6AA-21BF-42E8-8589-ED72D0C27E6A.image")
        let legacy = Data(#"{"width":390,"height":844,"asset":"D7F9B6AA-21BF-42E8-8589-ED72D0C27E6A"}"#.utf8)
        let fixture = Data("SAFE-PREVIEW-SYNTHETIC-ASSET".utf8)
        try legacy.write(to: oldProject)
        try fixture.write(to: oldImage)
        let harness = try SyntheticHarness(root: root)
        _ = try harness.createOrReopen()
        _ = try harness.save(width: 420, height: 900)
        XCTAssertEqual(try Data(contentsOf: oldProject), legacy)
        XCTAssertEqual(try Data(contentsOf: oldImage), fixture)
    }

    func testStaleAndIntegrityButtonsUseTheActualSaveAndReopenMethods() throws {
        let harness = try SyntheticHarness(root: root)
        let original = try harness.createOrReopen()
        for result in [try harness.testStaleEditor(), try harness.testSameSizeImageSubstitution(), try harness.testLegacyDraft()] {
            XCTAssertTrue(result.hasPrefix("PASS:"), result)
            XCTAssertEqual(try harness.reopen(), original)
        }
    }


    func testPreviewButtonsAndSelectedDrawingLeaveSavedSampleUnchanged() throws {
        let harness = try SyntheticHarness(root: root)
        let original = try harness.createOrReopen()
        for result in [try harness.testPreviewReference(), try harness.testPreviewClipping(),
                       try harness.testPreviewExtremes(), try harness.testSelectedPreview(SyntheticHarness.croppedViewport)] {
            XCTAssertTrue(result.hasPrefix("PASS:"), result)
            XCTAssertEqual(try harness.reopen(), original)
        }
    }


    func testHomeMockButtonsLeaveSavedSampleUnchanged() throws {
        let harness = try SyntheticHarness(root: root)
        let original = try harness.createOrReopen()
        for result in [try harness.testHomeReference(), try harness.testHomeCrop(), try harness.testHomeModels(),
                       try harness.testHomeExtremes(), try harness.testSelectedHome(model: .iPhone16ProMax,
                           candidate: DisplayPhoneModel.iPhone16ProMax.halfExample)] {
            XCTAssertTrue(result.hasPrefix("PASS:"), result)
            XCTAssertEqual(try harness.reopen(), original)
        }
    }

}
