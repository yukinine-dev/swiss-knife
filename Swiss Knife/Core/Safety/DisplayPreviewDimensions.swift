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

/// Apple publishes the native rectangular panel pixel dimensions and body sizes
/// below. These are sample-model references only, not a list of supported
/// resolution overrides or an identification of the phone running this app.
nonisolated enum DisplayPhoneModel: String, CaseIterable, Identifiable, Hashable, Sendable {
    case iPhone16ProMax, iPhone16Pro, iPhone15ProMax, iPhone16
    var id: String { rawValue }

    var title: String {
        switch self {
        case .iPhone16ProMax: return "iPhone 16 Pro Max"
        case .iPhone16Pro: return "iPhone 16 Pro"
        case .iPhone15ProMax: return "iPhone 15 Pro Max"
        case .iPhone16: return "iPhone 16"
        }
    }

    var native: DisplayPreviewDimensions {
        switch self {
        case .iPhone16ProMax: return DisplayPreviewDimensions(width: 1320, height: 2868)!
        case .iPhone16Pro: return DisplayPreviewDimensions(width: 1206, height: 2622)!
        case .iPhone15ProMax: return DisplayPreviewDimensions(width: 1290, height: 2796)!
        case .iPhone16: return DisplayPreviewDimensions(width: 1179, height: 2556)!
        }
    }

    var bodyWidthMM: Double {
        switch self {
        case .iPhone16ProMax: return 77.6
        case .iPhone16Pro: return 71.5
        case .iPhone15ProMax: return 76.7
        case .iPhone16: return 71.6
        }
    }

    var bodyHeightMM: Double {
        switch self {
        case .iPhone16ProMax: return 163.0
        case .iPhone16Pro: return 149.6
        case .iPhone15ProMax: return 159.9
        case .iPhone16: return 147.6
        }
    }

    var sourceURL: String {
        switch self {
        case .iPhone16ProMax: return "https://support.apple.com/en-us/121032"
        case .iPhone16Pro: return "https://support.apple.com/en-us/121031"
        case .iPhone15ProMax: return "https://support.apple.com/en-us/111828"
        case .iPhone16: return "https://support.apple.com/en-us/121029"
        }
    }

    var halfExample: DisplayPreviewDimensions {
        DisplayPreviewDimensions(width: native.width / 2, height: native.height / 2)!
    }

    var landscapeExample: DisplayPreviewDimensions {
        DisplayPreviewDimensions(width: native.height, height: native.width)!
    }
}

/// A centered home-screen illustration in a fixed stylized model body.
/// The selected dimensions define a toy viewport centered on the sample;
/// it is uniformly fitted in a fixed screen mask, never an iOS compositor.
/// All positions are synthetic, not actual safe areas, font metrics or app data.
nonisolated struct DisplayHomeLayout: Sendable {
    typealias Rect = DisplayPreviewLayout.Rect
    typealias FitReport = DisplayPreviewLayout.FitReport
    typealias Visibility = DisplayPreviewLayout.Visibility

    enum Element: Equatable, Sendable {
        case time, status, app(Int), dock(Int), pageDots, indicator
    }

    struct Placement: Equatable, Sendable {
        let element: Element
        let frame: Rect
        let visibleFrame: Rect?
        let visibility: Visibility
    }

    struct Fragment: Equatable, Sendable {
        let visibleFrame: Rect
        /// A full-frame draw is allowed only when it remains bounded.
        /// Nil at extreme zoom means draw its visible color fragment instead.
        let fullFrame: Rect?
    }

    struct DrawnElement: Equatable, Sendable {
        let element: Element
        let fragment: Fragment
        let clipped: Bool
    }

    struct Drawing: Equatable, Sendable {
        let container: DisplayPreviewDimensions.FittedSize
        let body: Rect
        let screen: Rect
        let viewport: Rect
        let dockBackground: Fragment?
        let elements: [DrawnElement]
    }

    static let maximumDrawingExtent: Double = 2048
    static let maximumPrimitiveExtent: Double = 4096
    static let gridCount = 20
    static let dockCount = 4

    let model: DisplayPhoneModel
    let viewport: DisplayPreviewDimensions
    let logicalViewport: Rect
    let placements: [Placement]
    private let logicalDock: Rect

    init(model: DisplayPhoneModel, viewport: DisplayPreviewDimensions) {
        self.model = model
        self.viewport = viewport
        let ref = model.native
        let rw = Double(ref.width), rh = Double(ref.height)
        let vw = Double(viewport.width), vh = Double(viewport.height)
        let selected = Rect(x: (rw - vw) / 2, y: (rh - vh) / 2, width: vw, height: vh)
        logicalViewport = selected
        func relative(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> Rect {
            Rect(x: x * rw, y: y * rh, width: w * rw, height: h * rh)
        }
        // A familiar but generic 4-column sample screen. No real app icons,
        // personal content, layout APIs or platform-dependent rendering input.
        var items: [(Element, Rect)] = [
            (.time, relative(0.075, 0.035, 0.24, 0.041)),
            (.status, relative(0.67, 0.035, 0.255, 0.041)),
        ]
        for row in 0..<5 {
            for col in 0..<4 {
                items.append((.app(row * 4 + col),
                              relative(0.06 + Double(col) * 0.225,
                                       0.12 + Double(row) * 0.12, 0.205, 0.115)))
            }
        }
        items.append((.pageDots, relative(0.40, 0.756, 0.20, 0.028)))
        logicalDock = relative(0.045, 0.805, 0.91, 0.135)
        for col in 0..<Self.dockCount {
            items.append((.dock(col), relative(0.115 + Double(col) * 0.196, 0.828, 0.182, 0.088)))
        }
        items.append((.indicator, relative(0.32, 0.965, 0.36, 0.012)))
        placements = items.map { element, frame in
            let visible = Self.intersect(frame, selected)
            let visibility: Visibility
            if visible == nil { visibility = .outside }
            else if Self.contains(selected, frame) { visibility = .inside }
            else { visibility = .partial }
            return Placement(element: element, frame: frame, visibleFrame: visible, visibility: visibility)
        }
    }

    var report: FitReport {
        FitReport(fullyVisible: placements.filter { $0.visibility == .inside }.count,
                  partiallyVisible: placements.filter { $0.visibility == .partial }.count,
                  outside: placements.filter { $0.visibility == .outside }.count)
    }

    var relativeWidthPercent: Double { 100 * Double(viewport.width) / Double(model.native.width) }
    var relativeHeightPercent: Double { 100 * Double(viewport.height) / Double(model.native.height) }

    private static func contains(_ outer: Rect, _ inner: Rect) -> Bool {
        inner.x >= outer.x && inner.y >= outer.y && inner.maxX <= outer.maxX && inner.maxY <= outer.maxY
    }

    private static func intersect(_ a: Rect, _ b: Rect) -> Rect? {
        let left = max(a.x, b.x), top = max(a.y, b.y)
        let right = min(a.maxX, b.maxX), bottom = min(a.maxY, b.maxY)
        guard right > left, bottom > top else { return nil }
        return Rect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// The physical mock body and its screen do not change between before
    /// and after. Only the centered rectangular sample viewport changes.
    /// Full rectangles are capped; visible fragments are clipped to the
    /// viewport before being returned to the vector renderer.
    func drawing(maxWidth: Double, maxHeight: Double) -> Drawing? {
        guard maxWidth.isFinite, maxHeight.isFinite, maxWidth > 0, maxHeight > 0 else { return nil }
        let cw = min(maxWidth, Self.maximumDrawingExtent), ch = min(maxHeight, Self.maximumDrawingExtent)
        let physicalScale = min(cw * 0.88 / model.bodyWidthMM, ch * 0.94 / model.bodyHeightMM)
        let bw = model.bodyWidthMM * physicalScale, bh = model.bodyHeightMM * physicalScale
        guard bw.isFinite, bh.isFinite, bw > 0, bh > 0 else { return nil }
        let body = Rect(x: (cw - bw) / 2, y: (ch - bh) / 2, width: bw, height: bh)
        let bezel = min(bw * 0.035, bh * 0.017)
        guard let screenSize = model.native.fit(maxWidth: bw - 2 * bezel, maxHeight: bh - 2 * bezel) else { return nil }
        let screen = Rect(x: body.x + (bw - screenSize.width) / 2,
                          y: body.y + (bh - screenSize.height) / 2,
                          width: screenSize.width, height: screenSize.height)
        guard let fitted = viewport.fit(maxWidth: screen.width, maxHeight: screen.height) else { return nil }
        let fittedViewport = Rect(x: screen.x + (screen.width - fitted.width) / 2,
                                  y: screen.y + (screen.height - fitted.height) / 2,
                                  width: fitted.width, height: fitted.height)
        let sx = fitted.width / Double(viewport.width)
        let sy = fitted.height / Double(viewport.height)

        func transform(_ r: Rect) -> Rect {
            Rect(x: fittedViewport.x + (r.x - logicalViewport.x) * sx,
                 y: fittedViewport.y + (r.y - logicalViewport.y) * sy,
                 width: r.width * sx, height: r.height * sy)
        }

        func fragment(_ full: Rect, visible: Rect?) -> Fragment? {
            guard let visible, let bounded = Self.intersect(transform(visible), fittedViewport),
                  bounded.width > 0, bounded.height > 0 else { return nil }
            let transformed = transform(full)
            let values = [transformed.x, transformed.y, transformed.width, transformed.height,
                          transformed.maxX, transformed.maxY]
            let canDrawFull = values.allSatisfy { $0.isFinite && abs($0) <= Self.maximumPrimitiveExtent } &&
                transformed.width > 0 && transformed.height > 0
            return Fragment(visibleFrame: bounded, fullFrame: canDrawFull ? transformed : nil)
        }

        let elements = placements.compactMap { item -> DrawnElement? in
            guard let part = fragment(item.frame, visible: item.visibleFrame) else { return nil }
            return DrawnElement(element: item.element, fragment: part, clipped: item.visibility == .partial)
        }
        let dock = fragment(logicalDock, visible: Self.intersect(logicalDock, logicalViewport))
        return Drawing(container: .init(width: cw, height: ch), body: body, screen: screen,
                       viewport: fittedViewport, dockBackground: dock, elements: elements)
    }
}
