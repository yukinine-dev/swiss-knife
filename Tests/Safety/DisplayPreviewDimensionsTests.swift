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

    func testRatiosRemainExactAtExtremeSizes() throws {
        XCTAssertEqual(try XCTUnwrap(DisplayPreviewDimensions(width: 1200, height: 2400)).aspectLabel, "1:2")
        XCTAssertEqual(try XCTUnwrap(DisplayPreviewDimensions(width: 8192, height: 1)).aspectLabel, "8192:1")
        XCTAssertEqual(try XCTUnwrap(DisplayPreviewDimensions(width: 1, height: 8192)).aspectLabel, "1:8192")
        XCTAssertEqual(try XCTUnwrap(DisplayPreviewDimensions(width: 8192, height: 8192)).aspectLabel, "1:1")
    }

    func testReferenceAndLargerViewportShowAllSampleBlocksWithoutRelayout() throws {
        let reference = try XCTUnwrap(DisplayPreviewDimensions(width: 1000, height: 2000))
        let larger = try XCTUnwrap(DisplayPreviewDimensions(width: 2000, height: 4000))
        let current = DisplayPreviewLayout(reference: reference, viewport: reference)
        let candidate = DisplayPreviewLayout(reference: reference, viewport: larger)
        XCTAssertEqual(current.report.total, DisplayPreviewLayout.Element.allCases.count)
        XCTAssertEqual(current.report.fullyVisible, current.report.total)
        XCTAssertFalse(current.report.hasClipping)
        XCTAssertEqual(candidate.report, current.report)
        XCTAssertEqual(candidate.placements.map(\.frame), current.placements.map(\.frame))
        XCTAssertEqual(candidate.relativeWidthPercent, 200, accuracy: 0.0001)
        XCTAssertEqual(candidate.relativeHeightPercent, 200, accuracy: 0.0001)
        let drawing = try XCTUnwrap(candidate.drawing(maxWidth: 200, maxHeight: 400))
        let sample = try XCTUnwrap(drawing.referenceVisible)
        XCTAssertEqual(sample.width, drawing.viewport.width / 2, accuracy: 0.0001)
        XCTAssertEqual(sample.height, drawing.viewport.height / 2, accuracy: 0.0001)
    }

    func testSmallerViewportReportsActualPartialAndOutsideBlocks() throws {
        let reference = try XCTUnwrap(DisplayPreviewDimensions(width: 1000, height: 2000))
        let smaller = try XCTUnwrap(DisplayPreviewDimensions(width: 500, height: 1000))
        let current = DisplayPreviewLayout(reference: reference, viewport: reference)
        let layout = DisplayPreviewLayout(reference: reference, viewport: smaller)
        XCTAssertEqual(layout.placements.map(\.frame), current.placements.map(\.frame))
        XCTAssertEqual(layout.report.fullyVisible, 0)
        XCTAssertEqual(layout.report.partiallyVisible, 5)
        XCTAssertEqual(layout.report.outside, 8)
        XCTAssertTrue(layout.report.hasClipping)
        XCTAssertEqual(layout.relativeWidthPercent, 50, accuracy: 0.0001)
        XCTAssertEqual(layout.relativeHeightPercent, 50, accuracy: 0.0001)
        let status = try XCTUnwrap(layout.placements.first { $0.element == .status })
        XCTAssertEqual(status.visibility, .partial)
        XCTAssertEqual(status.frame.width, 880, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(status.visibleFrame).width, 440, accuracy: 0.0001)
        let action = try XCTUnwrap(layout.placements.first { $0.element == .action })
        XCTAssertEqual(action.visibility, .outside)
        XCTAssertNil(action.visibleFrame)
        let drawing = try XCTUnwrap(layout.drawing(maxWidth: 150, maxHeight: 300))
        XCTAssertEqual(drawing.elements.count, 5)
        XCTAssertTrue(drawing.elements.allSatisfy(\.clipped))
    }

    func testLandscapeComparisonDoesNotPretendToAdaptReferenceContent() throws {
        let reference = try XCTUnwrap(DisplayPreviewDimensions(width: 1000, height: 2000))
        let landscape = try XCTUnwrap(DisplayPreviewDimensions(width: 2000, height: 1000))
        let layout = DisplayPreviewLayout(reference: reference, viewport: landscape)
        let portrait = DisplayPreviewLayout(reference: reference, viewport: reference)
        XCTAssertEqual(layout.placements.map(\.frame), portrait.placements.map(\.frame))
        XCTAssertEqual(layout.relativeWidthPercent, 200, accuracy: 0.0001)
        XCTAssertEqual(layout.relativeHeightPercent, 50, accuracy: 0.0001)
        XCTAssertEqual(layout.report.fullyVisible, 5)
        XCTAssertEqual(layout.report.partiallyVisible, 1)
        XCTAssertEqual(layout.report.outside, 7)
        XCTAssertTrue(layout.report.hasClipping)
        XCTAssertEqual(landscape.aspectLabel, "2:1")
    }

    func testEveryDrawnFragmentRemainsBoundedForExtremeReferencesAndCandidates() throws {
        let pairs = [(1, 1), (1, 8192), (8192, 1), (8192, 8192), (1170, 2532)]
        for referencePair in pairs {
            let reference = try XCTUnwrap(DisplayPreviewDimensions(width: referencePair.0, height: referencePair.1))
            for candidatePair in pairs {
                let viewport = try XCTUnwrap(DisplayPreviewDimensions(width: candidatePair.0, height: candidatePair.1))
                let layout = DisplayPreviewLayout(reference: reference, viewport: viewport)
                XCTAssertEqual(layout.report.total, DisplayPreviewLayout.Element.allCases.count)
                XCTAssertTrue(layout.relativeWidthPercent.isFinite && layout.relativeHeightPercent.isFinite)
                for container in [(160.0, 230.0), (Double.greatestFiniteMagnitude, Double.greatestFiniteMagnitude)] {
                    let drawing = try XCTUnwrap(layout.drawing(maxWidth: container.0, maxHeight: container.1))
                    XCTAssertGreaterThan(drawing.viewport.width, 0)
                    XCTAssertGreaterThan(drawing.viewport.height, 0)
                    XCTAssertLessThanOrEqual(drawing.viewport.width, min(container.0, DisplayPreviewLayout.maximumDrawingExtent))
                    XCTAssertLessThanOrEqual(drawing.viewport.height, min(container.1, DisplayPreviewLayout.maximumDrawingExtent))
                    var rects = drawing.elements.map(\.visibleFrame)
                    if let region = drawing.referenceVisible { rects.append(region) }
                    for rect in rects {
                        XCTAssertTrue(rect.x.isFinite && rect.y.isFinite && rect.width.isFinite && rect.height.isFinite)
                        XCTAssertGreaterThanOrEqual(rect.x, 0)
                        XCTAssertGreaterThanOrEqual(rect.y, 0)
                        XCTAssertGreaterThan(rect.width, 0)
                        XCTAssertGreaterThan(rect.height, 0)
                        XCTAssertLessThanOrEqual(rect.maxX, drawing.viewport.width + 0.000001)
                        XCTAssertLessThanOrEqual(rect.maxY, drawing.viewport.height + 0.000001)
                    }
                }
            }
        }
    }

    func testDrawingRejectsInvalidContainersAndDoesNotCountZeroAreaAsVisible() throws {
        let size = try XCTUnwrap(DisplayPreviewDimensions(width: 1170, height: 2532))
        let layout = DisplayPreviewLayout(reference: size, viewport: size)
        for bad in [0.0, -1.0, Double.infinity, Double.nan] {
            XCTAssertNil(layout.drawing(maxWidth: bad, maxHeight: 160))
            XCTAssertNil(layout.drawing(maxWidth: 160, maxHeight: bad))
        }
        let edge = DisplayPreviewLayout.Rect(x: 100, y: 1, width: 10, height: 10)
        XCTAssertNil(edge.intersection(width: 100, height: 100))
    }

    func testDisplayWriteAdmissionRemainsUnavailable() throws {
        XCTAssertFalse(DisplayChangeAdmission.isAvailable)
        XCTAssertThrowsError(try DisplayChangeAdmission.requireIndependentRecovery())
    }
}
