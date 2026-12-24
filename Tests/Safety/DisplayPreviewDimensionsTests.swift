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

    func testAppleModelReferencesAreExplicitNotDeviceDetection() throws {
        let expected: [(DisplayPhoneModel, Int, Int, String)] = [
            (.iPhone16ProMax, 1320, 2868, "121032"),
            (.iPhone16Pro, 1206, 2622, "121031"),
            (.iPhone15ProMax, 1290, 2796, "111828"),
            (.iPhone16, 1179, 2556, "121029")
        ]
        XCTAssertEqual(expected.count, DisplayPhoneModel.allCases.count)
        XCTAssertEqual(Set(expected.map { $0.0.id }).count, expected.count)
        for (model, width, height, article) in expected {
            XCTAssertEqual(model.native.width, width)
            XCTAssertEqual(model.native.height, height)
            XCTAssertEqual(model.sourceURL, "https://support.apple.com/en-us/" + article)
            XCTAssertGreaterThan(model.bodyWidthMM, 0)
            XCTAssertGreaterThan(model.bodyHeightMM, model.bodyWidthMM)
            let layout = DisplayHomeLayout(model: model, viewport: model.native)
            XCTAssertEqual(layout.report.fullyVisible, 28)
            XCTAssertFalse(layout.report.hasClipping)
        }
    }

    func testCenteredPhoneBodyAndScreenStayIdenticalBeforeAndAfter() throws {
        let model = DisplayPhoneModel.iPhone16ProMax
        let before = DisplayHomeLayout(model: model, viewport: model.native)
        let after = DisplayHomeLayout(model: model, viewport: model.halfExample)
        let a = try XCTUnwrap(before.drawing(maxWidth: 360, maxHeight: 640))
        let b = try XCTUnwrap(after.drawing(maxWidth: 360, maxHeight: 640))
        XCTAssertEqual(a.body, b.body)
        XCTAssertEqual(a.screen, b.screen)
        XCTAssertEqual(a.body.width / a.body.height, 77.6 / 163.0, accuracy: 0.000001)
        XCTAssertEqual(a.body.x + a.body.width / 2, 180, accuracy: 0.000001)
        XCTAssertEqual(a.body.y + a.body.height / 2, 320, accuracy: 0.000001)
        XCTAssertEqual(a.viewport.width, b.viewport.width, accuracy: 0.000001)
        XCTAssertEqual(a.viewport.height, b.viewport.height, accuracy: 0.000001)
        XCTAssertEqual(after.logicalViewport.x, 330, accuracy: 0.000001)
        XCTAssertEqual(after.logicalViewport.y, 717, accuracy: 0.000001)
        XCTAssertEqual(after.placements.map(\.frame), before.placements.map(\.frame))
        XCTAssertEqual(after.report.fullyVisible, 6)
        XCTAssertEqual(after.report.partiallyVisible, 10)
        XCTAssertEqual(after.report.outside, 12)
        XCTAssertTrue(after.report.hasClipping)
    }

    func testClippedIconKeepsOriginalFrameBehindVisibleFragment() throws {
        let model = DisplayPhoneModel.iPhone16ProMax
        let before = DisplayHomeLayout(model: model, viewport: model.native)
        let after = DisplayHomeLayout(model: model, viewport: model.halfExample)
        let a = try XCTUnwrap(before.drawing(maxWidth: 360, maxHeight: 640))
        let b = try XCTUnwrap(after.drawing(maxWidth: 360, maxHeight: 640))
        let original = try XCTUnwrap(a.elements.first { $0.element == .app(4) })
        let clipped = try XCTUnwrap(b.elements.first { $0.element == .app(4) })
        let originalFrame = try XCTUnwrap(original.fragment.fullFrame)
        let candidateFrame = try XCTUnwrap(clipped.fragment.fullFrame)
        XCTAssertTrue(clipped.clipped)
        XCTAssertLessThan(clipped.fragment.visibleFrame.width, candidateFrame.width)
        XCTAssertLessThan(clipped.fragment.visibleFrame.height, candidateFrame.height)
        XCTAssertEqual(candidateFrame.width, originalFrame.width * 2, accuracy: 0.000001)
        XCTAssertEqual(candidateFrame.height, originalFrame.height * 2, accuracy: 0.000001)
    }

    func testDifferentModelAndAspectStillFitInsideFixedScreen() throws {
        let first = DisplayHomeLayout(model: .iPhone16ProMax, viewport: DisplayPhoneModel.iPhone16ProMax.landscapeExample)
        let second = DisplayHomeLayout(model: .iPhone16Pro, viewport: DisplayPhoneModel.iPhone16Pro.landscapeExample)
        let a = try XCTUnwrap(first.drawing(maxWidth: 360, maxHeight: 640))
        let b = try XCTUnwrap(second.drawing(maxWidth: 360, maxHeight: 640))
        XCTAssertNotEqual(a.body.width / a.body.height, b.body.width / b.body.height)
        XCTAssertEqual(a.viewport.x + a.viewport.width / 2, a.screen.x + a.screen.width / 2, accuracy: 0.000001)
        XCTAssertEqual(a.viewport.y + a.viewport.height / 2, a.screen.y + a.screen.height / 2, accuracy: 0.000001)
        XCTAssertLessThan(a.viewport.height, a.screen.height)
        XCTAssertEqual(first.viewport.aspectLabel, DisplayPhoneModel.iPhone16ProMax.landscapeExample.aspectLabel)
        XCTAssertTrue(first.report.hasClipping)
    }

    func testPhoneExtremeDrawingsBoundEveryVisibleFragmentAndFullPrimitive() throws {
        let sizes = [(1, 8192), (8192, 1), (8192, 8192), (1, 1), (28, 1), (660, 1434)]
        func inside(_ r: DisplayHomeLayout.Rect, _ container: DisplayHomeLayout.Rect) {
            XCTAssertTrue([r.x, r.y, r.width, r.height, r.maxX, r.maxY].allSatisfy(\.isFinite))
            XCTAssertGreaterThan(r.width, 0)
            XCTAssertGreaterThan(r.height, 0)
            XCTAssertGreaterThanOrEqual(r.x + 0.000001, container.x)
            XCTAssertGreaterThanOrEqual(r.y + 0.000001, container.y)
            XCTAssertLessThanOrEqual(r.maxX, container.maxX + 0.000001)
            XCTAssertLessThanOrEqual(r.maxY, container.maxY + 0.000001)
        }
        for model in DisplayPhoneModel.allCases {
            for pair in sizes {
                let viewport = try XCTUnwrap(DisplayPreviewDimensions(width: pair.0, height: pair.1))
                let layout = DisplayHomeLayout(model: model, viewport: viewport)
                XCTAssertEqual(layout.report.total, 28)
                for container in [(360.0, 640.0), (Double.greatestFiniteMagnitude, Double.greatestFiniteMagnitude)] {
                    let drawing = try XCTUnwrap(layout.drawing(maxWidth: container.0, maxHeight: container.1))
                    let bound = DisplayHomeLayout.Rect(x: 0, y: 0, width: drawing.container.width, height: drawing.container.height)
                    XCTAssertLessThanOrEqual(bound.width, DisplayHomeLayout.maximumDrawingExtent)
                    XCTAssertLessThanOrEqual(bound.height, DisplayHomeLayout.maximumDrawingExtent)
                    inside(drawing.body, bound)
                    inside(drawing.screen, drawing.body)
                    inside(drawing.viewport, drawing.screen)
                    var fragments = drawing.elements.map(\.fragment)
                    if let dock = drawing.dockBackground { fragments.append(dock) }
                    for fragment in fragments {
                        inside(fragment.visibleFrame, drawing.viewport)
                        if let full = fragment.fullFrame {
                            for n in [full.x, full.y, full.width, full.height, full.maxX, full.maxY] {
                                XCTAssertTrue(n.isFinite)
                                XCTAssertLessThanOrEqual(abs(n), DisplayHomeLayout.maximumPrimitiveExtent)
                            }
                        }
                    }
                }
            }
        }
        // This centered one-pixel-high strip reaches the edge of two grid
        // cells. Their original expanded frames exceed the draw cap.
        let tiny = try XCTUnwrap(DisplayPreviewDimensions(width: 28, height: 1))
        let strip = DisplayHomeLayout(model: .iPhone16ProMax, viewport: tiny)
        let drawing = try XCTUnwrap(strip.drawing(maxWidth: 2048, maxHeight: 2048))
        XCTAssertFalse(drawing.elements.isEmpty)
        XCTAssertTrue(drawing.elements.contains { $0.fragment.fullFrame == nil && $0.clipped })
    }

    func testHomeLayoutRejectsInvalidContainers() {
        let model = DisplayPhoneModel.iPhone16ProMax
        let layout = DisplayHomeLayout(model: model, viewport: model.native)
        for value in [0.0, -1.0, Double.infinity, Double.nan] {
            XCTAssertNil(layout.drawing(maxWidth: value, maxHeight: 640))
            XCTAssertNil(layout.drawing(maxWidth: 360, maxHeight: value))
        }
    }

}
