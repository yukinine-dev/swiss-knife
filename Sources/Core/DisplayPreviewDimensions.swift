import Foundation

/// Pure geometry for an in-app illustration. The limits bound text input and
/// drawing math only; they say nothing about a device's supported resolutions.
nonisolated struct DisplayPreviewDimensions: Equatable, Sendable {
    static let maximumDimension = 8192

    let width: Int
    let height: Int

    init?(width: Int, height: Int) {
        guard (1...Self.maximumDimension).contains(width),
              (1...Self.maximumDimension).contains(height) else { return nil }
        self.width = width
        self.height = height
    }

    init?(widthText: String, heightText: String) {
        func parse(_ text: String) -> Int? {
            guard !text.isEmpty, text.utf8.count <= 4,
                  text.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return Int(text)
        }
        guard let width = parse(widthText), let height = parse(heightText) else { return nil }
        self.init(width: width, height: height)
    }

    var label: String { "\(width) × \(height)" }

    /// Exact integer ratio; unlike rounded decimal ratios this remains useful
    /// at the accepted extreme values (for example 1:8192).
    var aspectLabel: String {
        var a = width, b = height
        while b != 0 { let r = a % b; a = b; b = r }
        return "\(width / a):\(height / a)"
    }

    struct FittedSize: Equatable, Sendable {
        let width: Double
        let height: Double
    }

    /// Fits into the existing view; never allocates a width-by-height bitmap.
    func fit(maxWidth: Double, maxHeight: Double) -> FittedSize? {
        guard maxWidth.isFinite, maxHeight.isFinite, maxWidth > 0, maxHeight > 0 else { return nil }
        let scale = min(maxWidth / Double(width), maxHeight / Double(height))
        let w = min(maxWidth, Double(width) * scale)
        let h = min(maxHeight, Double(height) * scale)
        guard w.isFinite, h.isFinite, w > 0, h > 0 else { return nil }
        return FittedSize(width: w, height: h)
    }

}

/// Fixed synthetic app layout measured in reference-image units, not an iOS
/// model. Changing the viewport never relays out or shrinks these blocks.
/// A report of visible blocks is only a fact about this drawing.
nonisolated struct DisplayPreviewLayout: Sendable {
    enum Element: String, CaseIterable, Equatable, Sendable {
        case status, heading, action, search, feature, copyPrimary, copySecondary
        case tileMessage, tilePhoto, tileCalendar, tileSettings, navigation, indicator
    }

    enum Visibility: String, Equatable, Sendable { case inside, partial, outside }

    struct Rect: Equatable, Sendable {
        let x: Double
        let y: Double
        let width: Double
        let height: Double

        var maxX: Double { x + width }
        var maxY: Double { y + height }

        /// Edge contact has zero area and is not a visible block.
        func intersection(width: Double, height: Double) -> Rect? {
            let left = max(0, x), top = max(0, y)
            let right = min(width, maxX), bottom = min(height, maxY)
            guard right > left, bottom > top else { return nil }
            return Rect(x: left, y: top, width: right - left, height: bottom - top)
        }
    }

    struct Placement: Equatable, Sendable {
        let element: Element
        let frame: Rect
        let visibleFrame: Rect?
        let visibility: Visibility
    }

    struct FitReport: Equatable, Sendable {
        let fullyVisible: Int
        let partiallyVisible: Int
        let outside: Int
        var total: Int { fullyVisible + partiallyVisible + outside }
        var hasClipping: Bool { partiallyVisible != 0 || outside != 0 }
    }

    /// Normalized positions are in the reference viewport, independent of the
    /// selected candidate. These are bounded toy rectangles, not screen metrics.
    private static let template: [(Element, Rect)] = [
        (.status, Rect(x: 0.06, y: 0.04, width: 0.88, height: 0.04)),
        (.heading, Rect(x: 0.06, y: 0.105, width: 0.59, height: 0.055)),
        (.action, Rect(x: 0.73, y: 0.105, width: 0.21, height: 0.055)),
        (.search, Rect(x: 0.06, y: 0.19, width: 0.88, height: 0.065)),
        (.feature, Rect(x: 0.06, y: 0.29, width: 0.88, height: 0.16)),
        (.copyPrimary, Rect(x: 0.10, y: 0.48, width: 0.80, height: 0.045)),
        (.copySecondary, Rect(x: 0.10, y: 0.54, width: 0.67, height: 0.045)),
        (.tileMessage, Rect(x: 0.06, y: 0.64, width: 0.19, height: 0.10)),
        (.tilePhoto, Rect(x: 0.29, y: 0.64, width: 0.19, height: 0.10)),
        (.tileCalendar, Rect(x: 0.52, y: 0.64, width: 0.19, height: 0.10)),
        (.tileSettings, Rect(x: 0.75, y: 0.64, width: 0.19, height: 0.10)),
        (.navigation, Rect(x: 0.06, y: 0.82, width: 0.88, height: 0.09)),
        (.indicator, Rect(x: 0.32, y: 0.955, width: 0.36, height: 0.015)),
    ]

    let reference: DisplayPreviewDimensions
    let viewport: DisplayPreviewDimensions
    let placements: [Placement]

    init(reference: DisplayPreviewDimensions, viewport: DisplayPreviewDimensions) {
        self.reference = reference
        self.viewport = viewport
        let rw = Double(reference.width), rh = Double(reference.height)
        let vw = Double(viewport.width), vh = Double(viewport.height)
        placements = Self.template.map { kind, normalized in
            let frame = Rect(x: normalized.x * rw, y: normalized.y * rh,
                             width: normalized.width * rw, height: normalized.height * rh)
            let visible = frame.intersection(width: vw, height: vh)
            let visibility: Visibility
            if visible == nil { visibility = .outside }
            else if frame.maxX <= vw && frame.maxY <= vh { visibility = .inside }
            else { visibility = .partial }
            return Placement(element: kind, frame: frame, visibleFrame: visible, visibility: visibility)
        }
    }

    var report: FitReport {
        FitReport(fullyVisible: placements.filter { $0.visibility == .inside }.count,
                  partiallyVisible: placements.filter { $0.visibility == .partial }.count,
                  outside: placements.filter { $0.visibility == .outside }.count)
    }

    var relativeWidthPercent: Double { 100 * Double(viewport.width) / Double(reference.width) }
    var relativeHeightPercent: Double { 100 * Double(viewport.height) / Double(reference.height) }

    struct DrawnElement: Equatable, Sendable {
        let element: Element
        let visibleFrame: Rect
        let clipped: Bool
    }

    struct Drawing: Equatable, Sendable {
        let viewport: DisplayPreviewDimensions.FittedSize
        let referenceVisible: Rect?
        let elements: [DrawnElement]
    }

    /// Return only clipped, view-sized rectangles. Even a 1-by-1 candidate
    /// never creates enormous view frames or allocates a candidate-sized bitmap.
    static let maximumDrawingExtent: Double = 2048

    func drawing(maxWidth: Double, maxHeight: Double) -> Drawing? {
        guard maxWidth.isFinite, maxHeight.isFinite, maxWidth > 0, maxHeight > 0,
              let fitted = viewport.fit(maxWidth: min(maxWidth, Self.maximumDrawingExtent),
                                        maxHeight: min(maxHeight, Self.maximumDrawingExtent)) else { return nil }
        let sx = fitted.width / Double(viewport.width)
        let sy = fitted.height / Double(viewport.height)
        func scaled(_ frame: Rect) -> Rect? {
            let left = min(fitted.width, max(0, frame.x * sx))
            let top = min(fitted.height, max(0, frame.y * sy))
            let right = min(fitted.width, max(left, frame.maxX * sx))
            let bottom = min(fitted.height, max(top, frame.maxY * sy))
            guard right > left, bottom > top else { return nil }
            return Rect(x: left, y: top, width: right - left, height: bottom - top)
        }
        let referenceFrame = Rect(x: 0, y: 0, width: Double(reference.width), height: Double(reference.height))
        let visibleReference = referenceFrame.intersection(width: Double(viewport.width), height: Double(viewport.height))
            .flatMap { scaled($0) }
        let elements = placements.compactMap { item -> DrawnElement? in
            guard let visible = item.visibleFrame, let frame = scaled(visible) else { return nil }
            return DrawnElement(element: item.element, visibleFrame: frame, clipped: item.visibility == .partial)
        }
        return Drawing(viewport: fitted, referenceVisible: visibleReference, elements: elements)
    }
}
