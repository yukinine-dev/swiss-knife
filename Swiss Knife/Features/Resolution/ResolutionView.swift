import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The display feature is read-only until independent recovery is proven.
/// No engine connection or system-setting access is needed to view this screen.
struct ResolutionView: View {
    init(mgr: SwissKnifeManager) {}

    // Candidate dimensions exist only as ephemeral view state. They are never
    // passed to the display manager, stored as a system setting or applied.
    private enum PreviewField: Hashable { case width, height }
    @Environment(\.sizeCategory) private var sizeCategory
    @FocusState private var editingField: PreviewField?
    @State private var widthText = ""
    @State private var heightText = ""
    @State private var fullScreenPreview: DisplayPreviewSelection?
    @State private var backupStatus: ValidatedPlistBackup.Inspection = .missing
    @State private var document = DisplayBackupDocument()
    @State private var exporting = false
    @State private var message: String?

    private var reportedDimensions: DisplayPreviewDimensions? {
        let bounds = UIScreen.main.nativeBounds
        guard bounds.width.isFinite, bounds.height.isFinite,
              bounds.width > 0, bounds.height > 0,
              bounds.width <= CGFloat(DisplayPreviewDimensions.maximumDimension),
              bounds.height <= CGFloat(DisplayPreviewDimensions.maximumDimension) else { return nil }
        return DisplayPreviewDimensions(width: Int(bounds.width.rounded()), height: Int(bounds.height.rounded()))
    }

    private var reportedSize: String { reportedDimensions?.label ?? "—" }

    private var candidate: DisplayPreviewDimensions? {
        DisplayPreviewDimensions(widthText: widthText, heightText: heightText)
    }

    private var backupStatusKey: String {
        switch backupStatus {
        case .missing: return "displayBackupMissing"
        case .invalid: return "displayBackupInvalid"
        case .unverifiedDictionary: return "displayBackupUnverified"
        }
    }

    var body: some View {
        Form {
            Section(header: Text(RecoveryText.text("displayReadOnly"))) {
                Label(RecoveryText.text("displayReadOnly"), systemImage: "lock.shield")
                    .font(.headline)
                Text(RecoveryText.text("displayRecoveryRequired"))
                Text(RecoveryText.text("displayPresetNotProof"))
                    .foregroundColor(.secondary)
                HStack {
                    Text(RecoveryText.text("displayReportedSize"))
                    Spacer()
                    Text(reportedSize).monospacedDigit().foregroundColor(.secondary)
                }
            }

            previewSection

            Section(header: Text(RecoveryText.text("displayBackupTitle"))) {
                Text(RecoveryText.text(backupStatusKey))
                Text(RecoveryText.text("displayBackupWarning"))
                    .foregroundColor(.secondary)
                Button(RecoveryText.text("displayExportBackup")) {
                    do {
                        document = DisplayBackupDocument(data: try ResolutionManager.shared.backupForExport())
                        exporting = true
                    } catch { message = error.localizedDescription }
                }
                .disabled(backupStatus != .unverifiedDictionary)
                Button(RecoveryText.text("displayRefreshBackup")) { refresh() }
            }

            Section(header: Text(RecoveryText.text("deviceRecovery"))) {
                Text(RecoveryText.text("displayBlackScreenHelp"))
                Link(RecoveryText.text("appleHelp"), destination: URL(string: "https://support.apple.com/116940")!)
            }

            if let message {
                Section { Text(message).foregroundColor(.secondary) }
            }
        }
        .navigationTitle(L("Разрешение экрана"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button(RecoveryText.text("displayPreviewDone")) { editingField = nil }
            }
        }
        .onAppear {
            refresh()
            if widthText.isEmpty && heightText.isEmpty { resetPreview() }
        }
        .fullScreenCover(item: $fullScreenPreview) { selection in
            DisplayFullScreenPreview(selection: selection)
        }
        .fileExporter(isPresented: $exporting, document: document,
                      contentType: .propertyList, defaultFilename: "SwissKnife-display-backup-unverified") { result in
            if case .failure(let error) = result { message = error.localizedDescription }
        }
    }

    private var previewSection: some View {
        Section(header: Text(RecoveryText.text("displayPreviewTitle"))) {
            Text(RecoveryText.text("displayPreviewDisclaimer"))
                .foregroundColor(.secondary)

            Menu(RecoveryText.text("displayPreviewPreset")) {
                Button(RecoveryText.text("displayPreviewCurrent")) { resetPreview() }
                    .disabled(reportedDimensions == nil)
                ForEach(DisplayPreset.catalog) { preset in
                    Button("\(preset.name) · \(preset.label)") {
                        widthText = String(preset.width)
                        heightText = String(preset.height)
                    }
                }
            }

            HStack {
                Text(RecoveryText.text("displayPreviewWidth"))
                Spacer()
                TextField("px", text: boundedInput($widthText))
                    .focused($editingField, equals: .width)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .accessibilityLabel(RecoveryText.text("displayPreviewWidth"))
            }
            HStack {
                Text(RecoveryText.text("displayPreviewHeight"))
                Spacer()
                TextField("px", text: boundedInput($heightText))
                    .focused($editingField, equals: .height)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .accessibilityLabel(RecoveryText.text("displayPreviewHeight"))
            }

            if let candidate {
                let selection = previewSelection(candidate)
                if !selection.referenceIsReported {
                    Text(RecoveryText.text("displayPreviewDemoWarning"))
                        .font(.caption)
                }
                if sizeCategory.isAccessibilityCategory {
                    VStack(spacing: 16) { comparisonCards(selection) }
                } else {
                    HStack(alignment: .top, spacing: 12) { comparisonCards(selection) }
                }
                Text(RecoveryText.text("displayPreviewApproximate"))
                    .font(.caption)
                    .foregroundColor(.secondary)
                Button {
                    editingField = nil
                    fullScreenPreview = selection
                } label: {
                    Label(RecoveryText.text("displayPreviewFullScreen"), systemImage: "arrow.up.left.and.arrow.down.right")
                }
            } else {
                Text(RecoveryText.text("displayPreviewInvalid"))
                    .foregroundColor(.secondary)
            }

            Button(RecoveryText.text("displayPreviewReset")) { resetPreview() }
                .disabled(reportedDimensions == nil)

            Label(RecoveryText.text("displayPreviewSystemApplyBlocked"), systemImage: "lock.fill")
                .foregroundColor(.secondary)
                .accessibilityElement(children: .combine)
        }
    }

    private func previewSelection(_ candidate: DisplayPreviewDimensions) -> DisplayPreviewSelection {
        let current = reportedDimensions
        // Explicit demo reference when the reported bounds cannot be read.
        let reference = current ?? DisplayPreviewDimensions(width: 1170, height: 2532)!
        return DisplayPreviewSelection(reference: reference, candidate: candidate, referenceIsReported: current != nil)
    }

    @ViewBuilder private func comparisonCards(_ selection: DisplayPreviewSelection) -> some View {
        DisplayPreviewCard(title: selection.referenceTitle,
                           layout: DisplayPreviewLayout(reference: selection.reference, viewport: selection.reference))
        DisplayPreviewCard(title: RecoveryText.text("displayPreviewCandidate"),
                           layout: DisplayPreviewLayout(reference: selection.reference, viewport: selection.candidate))
    }

    private func boundedInput(_ text: Binding<String>) -> Binding<String> {
        Binding(get: { text.wrappedValue }, set: { value in
            // Retain invalid input as invalid instead of silently turning it
            // into a valid preset. Bound paste length for display only.
            text.wrappedValue = String(value.prefix(32))
        })
    }

    private func resetPreview() {
        guard let current = reportedDimensions else { return }
        widthText = String(current.width)
        heightText = String(current.height)
    }

    private func refresh() {
        backupStatus = ResolutionManager.shared.backupInspection
    }
}

private struct DisplayPreviewSelection: Identifiable {
    let id = UUID()
    let reference: DisplayPreviewDimensions
    let candidate: DisplayPreviewDimensions
    let referenceIsReported: Bool

    var referenceTitle: String {
        RecoveryText.text(referenceIsReported ? "displayPreviewCurrent" : "displayPreviewDemoReference")
    }
}

/// The fit report describes only the fixed toy interface. No "safe to apply"
/// state exists, even when every sample block is visible.
private struct DisplayPreviewFitSummary: View {
    let layout: DisplayPreviewLayout
    var body: some View {
        let report = layout.report
        VStack(alignment: .leading, spacing: 4) {
            Text(layout.viewport.label).font(.caption.monospacedDigit())
            Text("\(RecoveryText.text("displayPreviewAspect")): \(layout.viewport.aspectLabel)")
                .font(.caption)
            Text(RecoveryText.text("displayPreviewRelativeSize") + ": " +
                 String(format: "%.2f%% × %.2f%%", layout.relativeWidthPercent, layout.relativeHeightPercent))
                .font(.caption.monospacedDigit())
            Text("\(RecoveryText.text("displayPreviewFullyVisible")): \(report.fullyVisible)/\(report.total)")
                .font(.caption)
            Text("\(RecoveryText.text("displayPreviewPartial")): \(report.partiallyVisible) · \(RecoveryText.text("displayPreviewOutside")): \(report.outside)")
                .font(.caption)
            Text(RecoveryText.text(report.hasClipping ? "displayPreviewFitClipping" : "displayPreviewFitAll"))
                .font(.caption.weight(.medium))
                .foregroundColor(report.hasClipping ? .orange : .secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct DisplayPreviewCard: View {
    let title: String
    let layout: DisplayPreviewLayout
    var drawingHeight: CGFloat = 240

    var body: some View {
        VStack(spacing: 8) {
            Text(title)
                .font(.caption.weight(.medium))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            DisplaySyntheticCanvas(layout: layout, labels: .init(
                heading: RecoveryText.text("displaySampleHeading"),
                search: RecoveryText.text("displaySampleSearch"),
                feature: RecoveryText.text("displaySampleFeature"),
                copyPrimary: RecoveryText.text("displaySampleCopyPrimary"),
                copySecondary: RecoveryText.text("displaySampleCopySecondary"),
                navigation: RecoveryText.text("displaySampleNavigation")))
                .frame(height: drawingHeight)
            DisplayPreviewFitSummary(layout: layout)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// A full-screen *app* presentation of the same synthetic layout. The selected
/// viewport is never passed outside these value types, including on dismissal.
private struct DisplayFullScreenPreview: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.sizeCategory) private var sizeCategory
    @State private var showCandidate = true
    let selection: DisplayPreviewSelection

    private var selectedViewport: DisplayPreviewDimensions {
        showCandidate ? selection.candidate : selection.reference
    }

    private var selectionPicker: some View {
        Picker(RecoveryText.text("displayPreviewCompare"), selection: $showCandidate) {
            Text(selection.referenceTitle).tag(false)
            Text(RecoveryText.text("displayPreviewCandidate")).tag(true)
        }
    }

    var body: some View {
        NavigationView {
            GeometryReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Label(RecoveryText.text("displayPreviewSystemApplyBlocked"), systemImage: "lock.fill")
                            .font(.headline)
                        Text(RecoveryText.text("displayPreviewDisclaimer"))
                            .font(.subheadline)
                        if !selection.referenceIsReported {
                            Text(RecoveryText.text("displayPreviewDemoWarning")).font(.caption)
                        }
                        if sizeCategory.isAccessibilityCategory {
                            selectionPicker.pickerStyle(.menu)
                        } else {
                            selectionPicker.pickerStyle(.segmented)
                        }
                        Text("\(selection.referenceTitle): \(selection.reference.label) (\(selection.reference.aspectLabel))")
                            .font(.caption)
                        Text("\(RecoveryText.text("displayPreviewCandidate")): \(selection.candidate.label) (\(selection.candidate.aspectLabel))")
                            .font(.caption)
                        DisplayPreviewCard(title: showCandidate ? RecoveryText.text("displayPreviewCandidate") : selection.referenceTitle,
                                           layout: DisplayPreviewLayout(reference: selection.reference, viewport: selectedViewport),
                                           drawingHeight: max(220, min(740, proxy.size.height * 0.72)))
                        Text(RecoveryText.text("displayPreviewApproximate"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding()
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
            }
            .navigationTitle(RecoveryText.text("displayPreviewFullScreen"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(RecoveryText.text("displayPreviewDone")) { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

/// Generic noninteractive vector sample. All coordinates come from the clipped,
/// view-sized drawing result. No system UI snapshot or selected-size bitmap.
private struct DisplaySyntheticCanvas: View {
    struct Labels {
        let heading: String
        let search: String
        let feature: String
        let copyPrimary: String
        let copySecondary: String
        let navigation: String
    }

    let layout: DisplayPreviewLayout
    let labels: Labels

    var body: some View {
        Canvas { context, canvasSize in
            guard let drawing = layout.drawing(maxWidth: Double(canvasSize.width),
                                               maxHeight: Double(canvasSize.height)) else { return }
            let width = CGFloat(drawing.viewport.width), height = CGFloat(drawing.viewport.height)
            let origin = CGPoint(x: (canvasSize.width - width) / 2, y: (canvasSize.height - height) / 2)
            let bounds = CGRect(x: origin.x, y: origin.y, width: width, height: height)
            func rect(_ frame: DisplayPreviewLayout.Rect) -> CGRect {
                CGRect(x: origin.x + CGFloat(frame.x), y: origin.y + CGFloat(frame.y),
                       width: CGFloat(frame.width), height: CGFloat(frame.height))
            }
            var clippedContext = context
            clippedContext.clip(to: Path(bounds))
            // The blank area beyond the fixed sample is intentional. It is not
            // an assertion about how an actual operating system would lay out.
            clippedContext.fill(Path(bounds), with: .color(Color(red: 0.30, green: 0.36, blue: 0.43)))
            if let referenceVisible = drawing.referenceVisible {
                clippedContext.fill(Path(rect(referenceVisible)), with: .color(Color(red: 0.94, green: 0.96, blue: 0.99)))
            }
            for item in drawing.elements {
                render(item, in: rect(item.visibleFrame), context: clippedContext)
            }
            clippedContext.stroke(Path(bounds), with: .color(Color.gray), lineWidth: 1)
        }
        .accessibilityHidden(true)
    }

    private func render(_ item: DisplayPreviewLayout.DrawnElement, in rect: CGRect, context: GraphicsContext) {
        let radius = min(9, min(rect.width, rect.height) * 0.15)
        let shape = Path(roundedRect: rect, cornerRadius: radius)
        if item.clipped {
            // Show the actual visible fragment instead of shrinking the element
            // to fit. The accompanying text report also identifies clipping.
            context.fill(Path(rect), with: .color(Color.orange))
            context.stroke(Path(rect), with: .color(Color(red: 0.52, green: 0.20, blue: 0.04)),
                           lineWidth: min(1.5, min(rect.width, rect.height) * 0.15))
            return
        }

        let ink = Color(red: 0.11, green: 0.17, blue: 0.26)
        switch item.element {
        case .status:
            drawText("9:41  •••", in: rect, color: ink, weight: .semibold, context: context)
        case .heading:
            drawText(labels.heading, in: rect, color: ink, weight: .bold, context: context)
        case .action:
            context.fill(shape, with: .color(Color(red: 0.12, green: 0.33, blue: 0.76)))
            drawSymbol("plus", in: rect, color: .white, context: context)
        case .search:
            context.fill(shape, with: .color(Color(red: 0.82, green: 0.87, blue: 0.94)))
            drawText(labels.search, in: rect, color: ink, context: context)
        case .feature:
            context.fill(shape, with: .color(Color(red: 0.10, green: 0.32, blue: 0.55)))
            drawText(labels.feature, in: rect, color: .white, weight: .semibold, context: context)
        case .copyPrimary:
            drawText(labels.copyPrimary, in: rect, color: ink, weight: .medium, context: context)
        case .copySecondary:
            drawText(labels.copySecondary, in: rect, color: ink, context: context)
        case .tileMessage, .tilePhoto, .tileCalendar, .tileSettings:
            context.fill(shape, with: .color(Color(red: 0.81, green: 0.88, blue: 0.98)))
            let symbol: String
            switch item.element {
            case .tileMessage: symbol = "message.fill"
            case .tilePhoto: symbol = "photo.fill"
            case .tileCalendar: symbol = "calendar"
            default: symbol = "gearshape.fill"
            }
            drawSymbol(symbol, in: rect, color: ink, context: context)
        case .navigation:
            context.fill(shape, with: .color(Color.white))
            drawText(labels.navigation, in: rect, color: ink, context: context)
        case .indicator:
            context.fill(shape, with: .color(ink))
        }
    }

    private func drawText(_ value: String, in rect: CGRect, color: Color,
                          weight: Font.Weight = .regular, context: GraphicsContext) {
        let estimate = max(1, CGFloat(value.count) * 0.58)
        let pointSize = min(30, rect.height * 0.54, rect.width * 0.87 / estimate)
        guard pointSize >= 2 else { return }
        var clipped = context
        clipped.clip(to: Path(rect))
        clipped.draw(Text(value).font(.system(size: pointSize, weight: weight)).foregroundColor(color),
                     at: CGPoint(x: rect.midX, y: rect.midY))
    }

    private func drawSymbol(_ name: String, in rect: CGRect, color: Color, context: GraphicsContext) {
        let pointSize = min(36, min(rect.width, rect.height) * 0.48)
        guard pointSize >= 2 else { return }
        var clipped = context
        clipped.clip(to: Path(rect))
        clipped.draw(Text(Image(systemName: name)).font(.system(size: pointSize)).foregroundColor(color),
                     at: CGPoint(x: rect.midX, y: rect.midY))
    }
}

nonisolated struct DisplayBackupDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.propertyList]
    var data = Data()

    init(data: Data = Data()) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
        _ = try ValidatedPlistBackup.dictionary(data)
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        _ = try ValidatedPlistBackup.dictionary(data)
        return FileWrapper(regularFileWithContents: data)
    }
}
