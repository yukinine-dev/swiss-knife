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

    /// Illustrative relative icon/text size, not actual iOS rendering behavior.
    func schematicElementScale(reference: DisplayPreviewDimensions) -> Double {
        min(1.65, max(0.55, Double(reference.width) / Double(width)))
    }
}
