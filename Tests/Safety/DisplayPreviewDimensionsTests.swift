import XCTest
@testable import AppSafetyCore

final class DisplayPreviewDimensionsTests: XCTestCase {
    func testInvalidTextAndGeometryAreRejected() {
        for invalid in ["", "0", "-1", "1.5", "+123", " 123", "１２３", "99999", "8193"] {
            XCTAssertNil(DisplayPreviewDimensions(widthText: invalid, heightText: "100"))
            XCTAssertNil(DisplayPreviewDimensions(widthText: "100", heightText: invalid))
        }
        XCTAssertNil(DisplayPreviewDimensions(width: Int.max, height: 100))
        XCTAssertNil(DisplayPreviewDimensions(width: 100, height: Int.min))
        XCTAssertNotNil(DisplayPreviewDimensions(widthText: "8192", heightText: "1"))
    }

    func testFitPreservesPortraitAndLandscapeProportions() throws {
        let portrait = try XCTUnwrap(DisplayPreviewDimensions(width: 1200, height: 2400))
        let landscape = try XCTUnwrap(DisplayPreviewDimensions(width: 2400, height: 1200))
        let p = try XCTUnwrap(portrait.fit(maxWidth: 160, maxHeight: 220))
        let l = try XCTUnwrap(landscape.fit(maxWidth: 160, maxHeight: 220))
        XCTAssertEqual(p.width, 110, accuracy: 0.0001)
        XCTAssertEqual(p.height, 220, accuracy: 0.0001)
        XCTAssertEqual(l.width, 160, accuracy: 0.0001)
        XCTAssertEqual(l.height, 80, accuracy: 0.0001)
    }

    func testExtremeDimensionsStayInsidePreviewContainer() throws {
        for pair in [(1, 8192), (8192, 1), (8192, 8192)] {
            let model = try XCTUnwrap(DisplayPreviewDimensions(width: pair.0, height: pair.1))
            let size = try XCTUnwrap(model.fit(maxWidth: 140, maxHeight: 230))
            XCTAssertTrue(size.width.isFinite && size.height.isFinite)
            XCTAssertGreaterThan(size.width, 0)
            XCTAssertGreaterThan(size.height, 0)
            XCTAssertLessThanOrEqual(size.width, 140)
            XCTAssertLessThanOrEqual(size.height, 230)
        }
    }

    func testInvalidContainerNeverProducesDrawingSize() throws {
        let model = try XCTUnwrap(DisplayPreviewDimensions(width: 1170, height: 2532))
        for bad in [0.0, -1.0, Double.infinity, Double.nan] {
            XCTAssertNil(model.fit(maxWidth: bad, maxHeight: 160))
            XCTAssertNil(model.fit(maxWidth: 160, maxHeight: bad))
        }
    }

    func testSchematicScalingIsBoundedAndDoesNotAuthorizeDisplayMutation() throws {
        let reference = try XCTUnwrap(DisplayPreviewDimensions(width: 1200, height: 2400))
        let wide = try XCTUnwrap(DisplayPreviewDimensions(width: 8192, height: 8192))
        let narrow = try XCTUnwrap(DisplayPreviewDimensions(width: 1, height: 1))
        XCTAssertEqual(reference.schematicElementScale(reference: reference), 1)
        XCTAssertEqual(wide.schematicElementScale(reference: reference), 0.55)
        XCTAssertEqual(narrow.schematicElementScale(reference: reference), 1.65)
        XCTAssertFalse(DisplayChangeAdmission.isAvailable)
        XCTAssertThrowsError(try DisplayChangeAdmission.requireIndependentRecovery())
    }
}
