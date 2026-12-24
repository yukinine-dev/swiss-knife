import Foundation
import SwiftUI
import UniformTypeIdentifiers

@main
struct SafePreviewApp: App {
    var body: some Scene {
        WindowGroup { SafetyHarnessView() }
    }
}

private struct ReportDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    var data: Data
    init(data: Data = Data()) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        // This document is exported only; it is not an import interface.
        throw CocoaError(.fileReadUnsupportedScheme)
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private struct HarnessResult: Encodable {
    let caseID: String
    let status: String
    let detail: String
}

@MainActor
private final class HarnessModel: ObservableObject {
    @Published var width = 390.0
    @Published var height = 844.0
    @Published var landscape = false
    @Published private(set) var status = "Preparing a synthetic local sample…"
    @Published private(set) var ready = false
    @Published private(set) var results: [HarnessResult] = []
    var hasFailure: Bool { results.contains { $0.status == "FAIL" } }
    private var harness: SyntheticHarness?

    func open() {
        do {
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true)
            let root = support.appendingPathComponent("SwissKnifeSafePreview", isDirectory: true)
            let local = try SyntheticHarness(root: root)
            let sample = try local.createOrReopen()
            harness = local
            apply(sample)
            ready = true
            status = "Verified v3 synthetic sample opened."
        } catch {
            ready = false
            record("open", passed: false, detail: "Local sample blocked: \(error.localizedDescription)")
        }
    }

    private func apply(_ value: PreviewSample) {
        width = Double(value.width)
        height = Double(value.height)
    }

    func save() {
        guard ready, !hasFailure, let harness else { return }
        do {
            apply(try harness.save(width: Int(width), height: Int(height)))
            record("save", passed: true, detail: "Local synthetic sample saved and read back.")
        } catch {
            ready = false
            record("save", passed: false, detail: "Save stopped: \(error.localizedDescription)")
        }
    }

    func reopen() {
        guard !hasFailure else { return }
        guard let harness else { open(); return }
        do {
            apply(try harness.reopen())
            ready = true
            record("reopen", passed: true, detail: "Verified local sample reopened.")
        } catch {
            ready = false
            record("reopen", passed: false, detail: "Reopen blocked: \(error.localizedDescription)")
        }
    }

    func run(_ caseID: String, _ body: (SyntheticHarness) throws -> String) {
        guard ready, !hasFailure, let harness else { return }
        do {
            let result = try body(harness)
            guard result.hasPrefix("PASS: ") else { throw HarnessFailure.check("Unexpected test result: \(result)") }
            record(caseID, passed: true, detail: String(result.dropFirst(6)))
        } catch { record(caseID, passed: false, detail: error.localizedDescription) }
    }

    private func record(_ caseID: String, passed: Bool, detail: String) {
        let result = HarnessResult(caseID: caseID, status: passed ? "PASS" : "FAIL", detail: detail)
        status = "\(result.status) [\(caseID)]: \(detail)"
        results.append(result)
        if results.count > 60 { results.removeFirst(results.count - 60) }
    }

    func makeReport() throws -> Data {
        struct Report: Encodable {
            let scope = "Synthetic app-local tests only. No iOS settings, device recovery or system actions tested. Preview does not predict black screens."
            let version = 3
            let appVersion = "3.0"
            let appLocalSource = "b4958a3cb8f282c6fe9ae15d014934e6c6490aa9"
            let displayPreviewSource = "f329714ba9df0eef32faf7e186f24a7927a92c88"
            let width: Int
            let height: Int
            let passEntries: Int
            let failEntries: Int
            let results: [HarnessResult]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(Report(width: Int(width), height: Int(height),
            passEntries: results.filter { $0.status == "PASS" }.count,
            failEntries: results.filter { $0.status == "FAIL" }.count, results: results))
    }

    #if targetEnvironment(simulator)
    // Only the explicit CI simulator launch uses this path. It invokes the
    // same test methods as the visible buttons and writes a synthetic report.
    func runSimulatorSmokeIfRequested() -> Bool {
        guard ProcessInfo.processInfo.arguments.contains("--safe-preview-smoke") else { return false }
        run("disk-full") { try $0.testInsufficientSpace() }
        run("interrupted-save") { try $0.testInterruptedSave() }
        run("damaged-data") { try $0.testDamagedAsset() }
        run("missing-image") { try $0.testMissingAsset() }
        run("readback-error") { try $0.testReadbackFailure() }
        run("interrupted-startup") { try $0.testLocalStartupJournal() }
        run("stale-editor") { try $0.testStaleEditor() }
        run("same-size-png") { try $0.testSameSizeImageSubstitution() }
        run("legacy-draft") { try $0.testLegacyDraft() }
        run("preview-reference") { try $0.testPreviewReference() }
        run("preview-clipping") { try $0.testPreviewClipping() }
        run("preview-extremes") { try $0.testPreviewExtremes() }
        run("preview-selected") { try $0.testSelectedPreview(SyntheticHarness.croppedViewport) }
        do {
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true)
            let output = support.appendingPathComponent("SwissKnifeSafePreview/SimulatorSmokeReport.json")
            try makeReport().write(to: output, options: .atomic)
        } catch { record("simulator-report", passed: false, detail: error.localizedDescription) }
        return ready && !hasFailure
    }

    /// The CI launch checks the actual app modal appears, not an iOS setting.
    // This marker is emitted only in the simulator build on an explicit smoke launch.
    func confirmSimulatorPreviewPresented(_ candidate: DisplayPreviewDimensions) {
        guard ProcessInfo.processInfo.arguments.contains("--safe-preview-smoke") else { return }
        struct Marker: Encodable {
            let appVersion = "3.0"
            let width: Int
            let height: Int
            let fullyVisible: Int
            let partial: Int
            let outside: Int
        }
        let fit = DisplayPreviewLayout(reference: SyntheticHarness.displayReference, viewport: candidate).report
        do {
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true)
            let output = support.appendingPathComponent("SwissKnifeSafePreview/SimulatorPreviewPresented.json")
            let data = try JSONEncoder().encode(Marker(width: candidate.width, height: candidate.height,
                fullyVisible: fit.fullyVisible, partial: fit.partiallyVisible, outside: fit.outside))
            try data.write(to: output, options: .atomic)
        } catch { record("simulator-preview-marker", passed: false, detail: error.localizedDescription) }
    }
    #endif

}

private struct SafetyHarnessView: View {
    @StateObject private var model = HarnessModel()
    @Environment(\.sizeCategory) private var sizeCategory
    private enum ComparisonField: Hashable { case width, height }
    @FocusState private var comparisonField: ComparisonField?
    @State private var comparisonWidthText = "1170"
    @State private var comparisonHeightText = "2532"
    @State private var fullScreenPreview: StandaloneDisplaySelection?
    @State private var exporting = false
    @State private var report = ReportDocument()
    @State private var exportError: String?
    private var comparisonCandidate: DisplayPreviewDimensions? {
        DisplayPreviewDimensions(widthText: comparisonWidthText, heightText: comparisonHeightText)
    }
    private var previewWidth: Double { model.landscape ? model.height : model.width }
    private var previewHeight: Double { model.landscape ? model.width : model.height }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label("Isolated, offline test app • v3.0", systemImage: "lock.shield")
                        .font(.headline)
                        .foregroundStyle(.green)
                    Text("No system settings, network, imports, or other apps. Only synthetic files in this app's own storage. This version retains the verified v2 local sample format; the old v1 folder is not migrated.")
                    Text(model.status)
                        .foregroundStyle(model.hasFailure ? Color.red : Color.secondary)
                        .accessibilityIdentifier("harness-status")
                }
                comparisonSection
                Section("Preview geometry checks • v3") {
                    Button("Check reference fit") { model.run("preview-reference") { try $0.testPreviewReference() } }
                        .accessibilityIdentifier("preview-reference")
                    Button("Check cropped example") { model.run("preview-clipping") { try $0.testPreviewClipping() } }
                        .accessibilityIdentifier("preview-clipping")
                    Button("Check extreme preview sizes") { model.run("preview-extremes") { try $0.testPreviewExtremes() } }
                        .accessibilityIdentifier("preview-extremes")
                    Text("These PASS results check only the sample block geometry, not iOS safety.")
                        .font(.footnote)
                }
                .disabled(!model.ready || model.hasFailure)
                Section("Local saved sample (v2 file checks)") {
                    preview.frame(height: 270)
                    Text("\(Int(previewWidth)) × \(Int(previewHeight)) pt")
                        .font(.title3.monospacedDigit())
                    dimensionSlider("Width", value: $model.width, range: 240...1024)
                    dimensionSlider("Height", value: $model.height, range: 320...1366)
                    Toggle("Landscape preview", isOn: $model.landscape)
                    Button("Reset drawing") {
                        model.width = 390
                        model.height = 844
                        model.landscape = false
                    }
                    Text("These sliders belong to the separate saved synthetic sample. The resolution comparison above is independent.")
                        .font(.footnote)
                }
                Section("Synthetic local file") {
                    Button("Save sample and verify") { model.save() }
                        .disabled(!model.ready || model.hasFailure)
                        .accessibilityIdentifier("save-sample")
                    Button("Reopen saved sample") { model.reopen() }
                        .disabled(model.hasFailure)
                        .accessibilityIdentifier("reopen-sample")
                }
                Section("Safe fault simulations") {
                    Button("Artificial disk full") { model.run("disk-full") { try $0.testInsufficientSpace() } }
                    Button("Interrupted save / reopen / restore") { model.run("interrupted-save") { try $0.testInterruptedSave() } }
                    Button("Damaged synthetic data") { model.run("damaged-data") { try $0.testDamagedAsset() } }
                    Button("Missing synthetic image") { model.run("missing-image") { try $0.testMissingAsset() } }
                    Button("Injected readback error") { model.run("readback-error") { try $0.testReadbackFailure() } }
                    Button("Local interrupted startup") { model.run("interrupted-startup") { try $0.testLocalStartupJournal() } }
                    Text("Each case uses a separate synthetic test fixture. No real memory or disk exhaustion.")
                        .font(.footnote)
                }
                .disabled(!model.ready || model.hasFailure)
                Section("Image integrity checks (v2)") {
                    Button("Stale editor conflict") { model.run("stale-editor") { try $0.testStaleEditor() } }
                        .accessibilityIdentifier("stale-editor")
                    Button("Same-size PNG substitution") { model.run("same-size-png") { try $0.testSameSizeImageSubstitution() } }
                        .accessibilityIdentifier("same-size-png")
                    Button("Legacy draft (no checksums)") { model.run("legacy-draft") { try $0.testLegacyDraft() } }
                        .accessibilityIdentifier("legacy-draft")
                    Text("Only fixed 72-byte PNGs and test JSON. A PASS means an unsafe local write was refused.")
                        .font(.footnote)
                }
                .disabled(!model.ready || model.hasFailure)
                Section("Results") {
                    if model.hasFailure {
                        Text("Stop testing. Export this report; do not retry failed operations.")
                            .foregroundStyle(.red)
                    }
                    ForEach(Array(model.results.enumerated()), id: \.offset) { _, result in
                        Text("\(result.status) [\(result.caseID)]: \(result.detail)")
                            .font(.footnote)
                            .foregroundStyle(result.status == "FAIL" ? Color.red : Color.primary)
                    }
                    Button("Export synthetic JSON report") {
                        do {
                            report = ReportDocument(data: try model.makeReport())
                            exporting = true
                        } catch { exportError = error.localizedDescription }
                    }
                }
            }
            .navigationTitle("Swiss Knife Safe")
            .task {
                model.open()
                #if targetEnvironment(simulator)
                if model.runSimulatorSmokeIfRequested() {
                    let example = SyntheticHarness.croppedViewport
                    fullScreenPreview = StandaloneDisplaySelection(candidate: example)
                }
                #endif
            }
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { comparisonField = nil }
                }
            }
            .fullScreenCover(item: $fullScreenPreview) { selection in
                #if targetEnvironment(simulator)
                StandaloneDisplayFullScreen(selection: selection, onPresented: {
                    model.confirmSimulatorPreviewPresented(selection.candidate)
                })
                #else
                StandaloneDisplayFullScreen(selection: selection)
                #endif
            }
            .fileExporter(isPresented: $exporting, document: report, contentType: .json,
                          defaultFilename: "SwissKnife-Safe-v3-Report") { result in
                if case .failure(let error) = result { exportError = error.localizedDescription }
            }
            .alert("Export error", isPresented: Binding(
                get: { exportError != nil }, set: { if !$0 { exportError = nil } }
            )) {
                Button("OK") { exportError = nil }
            } message: { Text(exportError ?? "") }
        }
    }

    private var comparisonSection: some View {
        Section("Resolution comparison • v3") {
            Label("System application is unavailable", systemImage: "lock.fill")
                .font(.headline)
            Text("Demo reference: 1170 × 2532. These are synthetic sizes, not this iPhone's settings. The drawing cannot predict a black screen.")
                .font(.footnote)
            Menu("Example sizes") {
                Button("Match reference · 1170 × 2532") { setComparison(1170, 2532) }
                Button("Half-size · 585 × 1266") { setComparison(585, 1266) }
                Button("Landscape · 2532 × 1170") { setComparison(2532, 1170) }
                Button("Extreme narrow · 1 × 8192") { setComparison(1, 8192) }
                Button("Extreme short · 8192 × 1") { setComparison(8192, 1) }
                Button("Large square · 8192 × 8192") { setComparison(8192, 8192) }
            }
            HStack {
                Text("Candidate width")
                Spacer()
                TextField("px", text: boundedInput($comparisonWidthText))
                    .focused($comparisonField, equals: .width)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .accessibilityLabel("Candidate width")
            }
            HStack {
                Text("Candidate height")
                Spacer()
                TextField("px", text: boundedInput($comparisonHeightText))
                    .focused($comparisonField, equals: .height)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .accessibilityLabel("Candidate height")
            }
            if let candidate = comparisonCandidate {
                if sizeCategory.isAccessibilityCategory {
                    VStack(spacing: 14) { comparisonCards(candidate) }
                } else {
                    HStack(alignment: .top, spacing: 12) { comparisonCards(candidate) }
                }
                Text("Fixed sample blocks are anchored to the reference's top-left. Orange = clipped fragment; outside blocks are hidden. This is not iOS rendering.")
                    .font(.caption)
                Button("Open full-screen comparison") {
                    comparisonField = nil
                    fullScreenPreview = StandaloneDisplaySelection(candidate: candidate)
                }
                .accessibilityIdentifier("full-screen-comparison")
                Button("Check selected drawing") {
                    model.run("preview-selected") { try $0.testSelectedPreview(candidate) }
                }
                .disabled(!model.ready || model.hasFailure)
                .accessibilityIdentifier("preview-selected")
            } else {
                Text("Enter whole numbers 1…8192 for the drawing. This is not a list of safe iPhone resolutions.")
                    .font(.footnote)
            }
        }
    }

    @ViewBuilder private func comparisonCards(_ candidate: DisplayPreviewDimensions) -> some View {
        let reference = SyntheticHarness.displayReference
        StandaloneDisplayCard(title: "Demo reference", layout: DisplayPreviewLayout(reference: reference, viewport: reference))
        StandaloneDisplayCard(title: "Candidate", layout: DisplayPreviewLayout(reference: reference, viewport: candidate))
    }

    private func boundedInput(_ text: Binding<String>) -> Binding<String> {
        Binding(get: { text.wrappedValue }, set: { text.wrappedValue = String($0.prefix(32)) })
    }

    private func setComparison(_ width: Int, _ height: Int) {
        comparisonWidthText = String(width)
        comparisonHeightText = String(height)
        comparisonField = nil
    }

    private var preview: some View {
        GeometryReader { proxy in
            let scale = min(max(proxy.size.width - 32, 1) / CGFloat(previewWidth),
                            max(proxy.size.height - 32, 1) / CGFloat(previewHeight))
            let size = CGSize(width: CGFloat(previewWidth) * scale, height: CGFloat(previewHeight) * scale)
            ZStack {
                RoundedRectangle(cornerRadius: 16).fill(.quaternary)
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(.blue, lineWidth: 3)
                    .background(.blue.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                    .overlay { Image(systemName: "rectangle.dashed").font(.title2).foregroundStyle(.blue) }
                    .frame(width: size.width, height: size.height)
            }
        }
        .accessibilityLabel("Local display shape preview")
    }

    private func dimensionSlider(_ title: String, value: Binding<Double>,
                                 range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int(value.wrappedValue)) pt").monospacedDigit()
            }
            Slider(value: value, in: range, step: 1) { Text(title) }
        }
    }
}

private struct StandaloneDisplaySelection: Identifiable {
    let id = UUID()
    let candidate: DisplayPreviewDimensions
}

private struct StandaloneDisplayCard: View {
    let title: String
    let layout: DisplayPreviewLayout
    var drawingHeight: CGFloat = 240

    var body: some View {
        let fit = layout.report
        VStack(spacing: 8) {
            Text(title).font(.caption.weight(.medium))
            DisplaySyntheticCanvas(layout: layout, labels: .init(
                heading: "Sample", search: "Search", feature: "Sample card",
                copyPrimary: "Example text", copySecondary: "Second line", navigation: "Home · Menu"))
                .frame(height: drawingHeight)
            VStack(alignment: .leading, spacing: 4) {
                Text(layout.viewport.label).font(.caption.monospacedDigit())
                Text("Aspect ratio: \(layout.viewport.aspectLabel)").font(.caption)
                Text(String(format: "W × H vs reference: %.2f%% × %.2f%%", layout.relativeWidthPercent, layout.relativeHeightPercent))
                    .font(.caption.monospacedDigit())
                Text("Fully visible: \(fit.fullyVisible)/\(fit.total)").font(.caption)
                Text("Partial: \(fit.partiallyVisible) · Outside: \(fit.outside)").font(.caption)
                Text(fit.hasClipping ? "Sample blocks clipped or outside." : "All sample blocks visible. Not an iOS safety check.")
                    .font(.caption.weight(.medium))
                    .foregroundColor(fit.hasClipping ? .orange : .secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

private struct StandaloneDisplayFullScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.sizeCategory) private var sizeCategory
    @State private var showCandidate = true
    let selection: StandaloneDisplaySelection
    var onPresented: (() -> Void)? = nil

    private var selectionPicker: some View {
        Picker("Compare drawings", selection: $showCandidate) {
            Text("Demo reference").tag(false)
            Text("Candidate").tag(true)
        }
    }

    var body: some View {
        let reference = SyntheticHarness.displayReference
        let selected = showCandidate ? selection.candidate : reference
        NavigationStack {
            GeometryReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Label("System application is unavailable", systemImage: "lock.fill").font(.headline)
                        Text("Only the generic interface drawing changes. This cannot predict a black screen or establish iPhone compatibility.")
                            .font(.subheadline)
                        if sizeCategory.isAccessibilityCategory {
                            selectionPicker.pickerStyle(.menu)
                        } else {
                            selectionPicker.pickerStyle(.segmented)
                        }
                        Text("Demo reference: \(reference.label) (\(reference.aspectLabel))").font(.caption)
                        Text("Candidate: \(selection.candidate.label) (\(selection.candidate.aspectLabel))").font(.caption)
                        StandaloneDisplayCard(title: showCandidate ? "Candidate" : "Demo reference",
                                              layout: DisplayPreviewLayout(reference: reference, viewport: selected),
                                              drawingHeight: max(220, min(740, proxy.size.height * 0.72)))
                        Text("Fixed sample rectangles are not adapted to the candidate. Orange = clipped fragment. No device or system behavior is tested.")
                            .font(.caption)
                    }
                    .padding()
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("Full-screen preview")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
        }
        .onAppear { onPresented?() }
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

