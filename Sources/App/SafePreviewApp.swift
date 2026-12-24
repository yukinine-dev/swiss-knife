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
            status = "Verified v4 synthetic sample opened."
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
            let scope = "Synthetic app-local tests only. No iOS settings, device recovery or system actions tested. The centered home mock does not predict black screens."
            let version = 4
            let appVersion = "4.0"
            let appLocalSource = "b4958a3cb8f282c6fe9ae15d014934e6c6490aa9"
            let displayPreviewSource = "61c265482425d1a4d9b42e47a0d204a90fbc7ce5"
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
    // Only an explicit CI simulator launch uses these test and marker files.
    func runSimulatorSmoke(_ mode: HomeSmokeMode) -> Bool {
        run("disk-full") { try $0.testInsufficientSpace() }
        run("interrupted-save") { try $0.testInterruptedSave() }
        run("damaged-data") { try $0.testDamagedAsset() }
        run("missing-image") { try $0.testMissingAsset() }
        run("readback-error") { try $0.testReadbackFailure() }
        run("interrupted-startup") { try $0.testLocalStartupJournal() }
        run("stale-editor") { try $0.testStaleEditor() }
        run("same-size-png") { try $0.testSameSizeImageSubstitution() }
        run("legacy-draft") { try $0.testLegacyDraft() }
        run("home-reference") { try $0.testHomeReference() }
        run("home-crop") { try $0.testHomeCrop() }
        run("home-models") { try $0.testHomeModels() }
        run("home-extremes") { try $0.testHomeExtremes() }
        run("home-selected") { try $0.testSelectedHome(model: mode.model, candidate: mode.candidate) }
        do {
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true)
            let output = support.appendingPathComponent("SwissKnifeSafePreview/SimulatorSmokeReport-\(mode.rawValue).json")
            try makeReport().write(to: output, options: .atomic)
        } catch { record("simulator-report", passed: false, detail: error.localizedDescription) }
        return ready && !hasFailure
    }

    /// The marker comes from the actual presented Canvas geometry, not only
    /// the pure-method tests, and is verified against the captured screenshot mode.
    func confirmSimulatorMockPresented(_ mode: HomeSmokeMode, candidate: DisplayPreviewDimensions,
                                       showAfter: Bool, layout: DisplayHomeLayout, drawing: DisplayHomeLayout.Drawing) {
        struct Marker: Encodable {
            let appVersion = "4.0"
            let mode: String
            let modelID: String
            let candidateWidth: Int
            let candidateHeight: Int
            let viewportWidth: Int
            let viewportHeight: Int
            let showAfter: Bool
            let fullyVisible: Int
            let partial: Int
            let outside: Int
            let bodyWidth: Double
            let bodyHeight: Double
            let screenWidth: Double
            let screenHeight: Double
            let viewportDrawWidth: Double
            let viewportDrawHeight: Double
            let canvasWidth: Double
            let canvasHeight: Double
            let clippedVisibleFragments: Int
        }
        let fit = layout.report
        do {
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true)
            let output = support.appendingPathComponent("SwissKnifeSafePreview/SimulatorPreviewPresented-\(mode.rawValue).json")
            let marker = Marker(mode: mode.rawValue, modelID: layout.model.id,
                candidateWidth: candidate.width, candidateHeight: candidate.height,
                viewportWidth: layout.viewport.width, viewportHeight: layout.viewport.height,
                showAfter: showAfter, fullyVisible: fit.fullyVisible, partial: fit.partiallyVisible,
                outside: fit.outside, bodyWidth: drawing.body.width, bodyHeight: drawing.body.height,
                screenWidth: drawing.screen.width, screenHeight: drawing.screen.height,
                viewportDrawWidth: drawing.viewport.width, viewportDrawHeight: drawing.viewport.height,
                canvasWidth: drawing.container.width, canvasHeight: drawing.container.height,
                clippedVisibleFragments: drawing.elements.filter(\.clipped).count)
            try JSONEncoder().encode(marker).write(to: output, options: .atomic)
        } catch { record("simulator-preview-marker", passed: false, detail: error.localizedDescription) }
    }
    #endif

}


#if targetEnvironment(simulator)
private enum HomeSmokeMode: String {
    case before, after, alternate = "model"
    var model: DisplayPhoneModel { self == .alternate ? .iPhone16Pro : .iPhone16ProMax }
    var candidate: DisplayPreviewDimensions { self == .alternate ? model.native : model.halfExample }
    var showAfter: Bool { self != .before }

    static var requested: HomeSmokeMode? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let i = arguments.firstIndex(of: "--safe-preview-smoke"), i + 1 < arguments.count else { return nil }
        return HomeSmokeMode(rawValue: arguments[i + 1])
    }
}
#endif

private struct SafetyHarnessView: View {
    @StateObject private var model = HarnessModel()
    @State private var selectedPhone: DisplayPhoneModel = .iPhone16ProMax
    @State private var comparisonWidthText = "1320"
    @State private var comparisonHeightText = "2868"
    @State private var showAfter = true
    @State private var fullScreenPreview = false
    #if targetEnvironment(simulator)
    @State private var smokeMode: HomeSmokeMode?
    #endif
    @State private var exporting = false
    @State private var report = ReportDocument()
    @State private var exportError: String?
    private var previewWidth: Double { model.landscape ? model.height : model.width }
    private var previewHeight: Double { model.landscape ? model.width : model.height }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label("Isolated, offline test app • v4.0", systemImage: "lock.shield")
                        .font(.headline)
                        .foregroundStyle(.green)
                    Text("No system settings, network, imports, or other apps. Only synthetic files in this app's own storage. This version retains the verified v2 local sample format; the old v1 folder is not migrated.")
                    Text(model.status)
                        .foregroundStyle(model.hasFailure ? Color.red : Color.secondary)
                        .accessibilityIdentifier("harness-status")
                }
                comparisonSection
                Section("Home mock checks • v4") {
                    Button("Check reference fit") { model.run("home-reference") { try $0.testHomeReference() } }
                        .accessibilityIdentifier("home-reference")
                    Button("Check centered crop") { model.run("home-crop") { try $0.testHomeCrop() } }
                        .accessibilityIdentifier("home-crop")
                    Button("Check phone models") { model.run("home-models") { try $0.testHomeModels() } }
                        .accessibilityIdentifier("home-models")
                    Button("Check extreme mock sizes") { model.run("home-extremes") { try $0.testHomeExtremes() } }
                        .accessibilityIdentifier("home-extremes")
                    Text("These PASS results check only the fixed toy geometry, not iOS safety.")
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
                if let mode = HomeSmokeMode.requested, model.runSimulatorSmoke(mode) {
                    smokeMode = mode
                    selectedPhone = mode.model
                    comparisonWidthText = String(mode.candidate.width)
                    comparisonHeightText = String(mode.candidate.height)
                    showAfter = mode.showAfter
                    fullScreenPreview = true
                }
                #endif
            }
            .fullScreenCover(isPresented: $fullScreenPreview) {
                #if targetEnvironment(simulator)
                StandaloneHomeFullScreen(model: $selectedPhone, widthText: $comparisonWidthText,
                    heightText: $comparisonHeightText, showAfter: $showAfter, allowChecks: model.ready && !model.hasFailure,
                    onCheck: checkSelected, onLayout: { layout, drawing in
                        if let mode = smokeMode,
                           let candidate = DisplayPreviewDimensions(widthText: comparisonWidthText, heightText: comparisonHeightText) {
                            model.confirmSimulatorMockPresented(mode, candidate: candidate, showAfter: showAfter,
                                                               layout: layout, drawing: drawing)
                        }
                    })
                #else
                StandaloneHomeFullScreen(model: $selectedPhone, widthText: $comparisonWidthText,
                    heightText: $comparisonHeightText, showAfter: $showAfter, allowChecks: model.ready && !model.hasFailure,
                    onCheck: checkSelected)
                #endif
            }
            .fileExporter(isPresented: $exporting, document: report, contentType: .json,
                          defaultFilename: "SwissKnife-Safe-v4-Report") { result in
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
        Section("iPhone home-screen mock • v4") {
            Label("System application is unavailable", systemImage: "lock.fill")
                .font(.headline)
            Text("Visual model only. The drawing cannot predict a black screen.")
                .font(.footnote)
            StandaloneHomePanel(model: $selectedPhone, widthText: $comparisonWidthText,
                                heightText: $comparisonHeightText, showAfter: $showAfter,
                                drawingHeight: 370, allowChecks: model.ready && !model.hasFailure,
                                onCheck: checkSelected)
            Button("Open full-screen iPhone mock") { fullScreenPreview = true }
                .accessibilityIdentifier("full-screen-comparison")
        }
    }

    private func checkSelected(_ phone: DisplayPhoneModel, _ candidate: DisplayPreviewDimensions) {
        model.run("home-selected") { try $0.testSelectedHome(model: phone, candidate: candidate) }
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

private struct StandaloneHomePanel: View {
    @Environment(\.sizeCategory) private var sizeCategory
    private enum Field: Hashable { case width, height }
    @FocusState private var field: Field?
    @Binding var model: DisplayPhoneModel
    @Binding var widthText: String
    @Binding var heightText: String
    @Binding var showAfter: Bool
    var drawingHeight: CGFloat
    var allowChecks: Bool
    var onCheck: (DisplayPhoneModel, DisplayPreviewDimensions) -> Void
    var onLayout: ((DisplayHomeLayout, DisplayHomeLayout.Drawing) -> Void)? = nil

    private static let labels = ["Messages", "Camera", "Photos", "Calendar", "Maps", "Weather", "Clock", "Notes", "Mail", "Music", "Books", "Files", "Calculator", "Compass", "Health", "Settings", "Reminders", "Wallet", "News", "Shop"]
    private var candidate: DisplayPreviewDimensions? {
        DisplayPreviewDimensions(widthText: widthText, heightText: heightText)
    }
    private var selected: DisplayPreviewDimensions? { showAfter ? candidate : model.native }

    private var modelBinding: Binding<DisplayPhoneModel> {
        Binding(get: { model }, set: { newModel in
            model = newModel
            setDimensions(newModel.native)
        })
    }

    private var comparisonPicker: some View {
        Picker("Compare mock", selection: $showAfter) {
            Text("Before (reference)").tag(false)
            Text("After (mock)").tag(true)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Picker("Mock model", selection: modelBinding) {
                ForEach(DisplayPhoneModel.allCases) { item in Text(item.title).tag(item) }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("mock-model")
            Text("Model reference: \(model.native.label) px").font(.caption.monospacedDigit())
            Menu("Example sizes") {
                Button("Model size · \(model.native.label)") { setDimensions(model.native) }
                Button("Half-size · \(model.halfExample.label)") { setDimensions(model.halfExample) }
                Button("Landscape · \(model.landscapeExample.label)") { setDimensions(model.landscapeExample) }
                Button("Extreme narrow · 1 × 8192") { setDimensions(DisplayPreviewDimensions(width: 1, height: 8192)!) }
                Button("Extreme short · 8192 × 1") { setDimensions(DisplayPreviewDimensions(width: 8192, height: 1)!) }
                Button("Large square · 8192 × 8192") { setDimensions(DisplayPreviewDimensions(width: 8192, height: 8192)!) }
            }
            if sizeCategory.isAccessibilityCategory {
                VStack(spacing: 8) { widthField; heightField }
            } else {
                HStack(spacing: 10) { widthField; heightField }
            }
            if sizeCategory.isAccessibilityCategory {
                comparisonPicker.pickerStyle(.menu)
            } else {
                comparisonPicker.pickerStyle(.segmented)
            }
            if let selected {
                let layout = DisplayHomeLayout(model: model, viewport: selected)
                let fit = layout.report
                Text("Fully visible: \(fit.fullyVisible)/\(fit.total) · Partial: \(fit.partiallyVisible) · Outside: \(fit.outside)")
                    .font(.caption.monospacedDigit())
                    .foregroundColor(fit.hasClipping ? .orange : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                DisplayHomeCanvas(layout: layout, labels: Self.labels, onLayout: { drawing in
                    onLayout?(layout, drawing)
                })
                .frame(height: drawingHeight)
                StandaloneHomeSummary(layout: layout)
            } else {
                Text("Enter whole numbers 1…8192 for the drawing. This is not a list of safe iPhone resolutions.")
                    .font(.footnote)
            }
            if let candidate {
                Button("Check selected mock") { onCheck(model, candidate) }
                    .disabled(!allowChecks)
                    .accessibilityIdentifier("home-selected")
            }
            Text("Orange outlines mark clipped content. The body and screen stay fixed; the candidate is a centered, fitted toy viewport. The cutout and labels are approximate; no actual iOS layout is measured.")
                .font(.caption).foregroundColor(.secondary)
            Text("Model reference from Apple technical specifications: \(model.sourceURL)")
                .font(.caption2).foregroundColor(.secondary)
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { field = nil }
            }
        }
    }

    private var widthField: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Candidate width (px)").font(.caption)
            TextField("px", text: boundedInput($widthText))
                .focused($field, equals: .width)
                .keyboardType(.numberPad)
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
                .accessibilityLabel("Candidate width")
        }
        .frame(maxWidth: .infinity)
    }

    private var heightField: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Candidate height (px)").font(.caption)
            TextField("px", text: boundedInput($heightText))
                .focused($field, equals: .height)
                .keyboardType(.numberPad)
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
                .accessibilityLabel("Candidate height")
        }
        .frame(maxWidth: .infinity)
    }

    private func setDimensions(_ value: DisplayPreviewDimensions) {
        widthText = String(value.width)
        heightText = String(value.height)
        showAfter = true
        field = nil
    }

    private func boundedInput(_ text: Binding<String>) -> Binding<String> {
        Binding(get: { text.wrappedValue }, set: { value in
            text.wrappedValue = String(value.prefix(32))
            showAfter = true
        })
    }
}

private struct StandaloneHomeSummary: View {
    let layout: DisplayHomeLayout
    var body: some View {
        let fit = layout.report
        VStack(alignment: .leading, spacing: 4) {
            Text("\(layout.model.title) · \(layout.viewport.label) (\(layout.viewport.aspectLabel))")
                .font(.caption.weight(.medium).monospacedDigit())
            Text(String(format: "W × H vs reference: %.2f%% × %.2f%%", layout.relativeWidthPercent, layout.relativeHeightPercent))
                .font(.caption.monospacedDigit())
            Text(fit.hasClipping ? "Sample regions clipped or outside." : "All sample regions visible. Not an iOS safety check.")
                .font(.caption.weight(.medium))
                .foregroundColor(fit.hasClipping ? .orange : .secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

private struct StandaloneHomeFullScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var model: DisplayPhoneModel
    @Binding var widthText: String
    @Binding var heightText: String
    @Binding var showAfter: Bool
    var allowChecks: Bool
    var onCheck: (DisplayPhoneModel, DisplayPreviewDimensions) -> Void
    var onLayout: ((DisplayHomeLayout, DisplayHomeLayout.Drawing) -> Void)? = nil

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("System application is unavailable", systemImage: "lock.fill").font(.headline)
                        Text("Visual mock, not a black-screen prediction.").font(.caption)
                        StandaloneHomePanel(model: $model, widthText: $widthText, heightText: $heightText, showAfter: $showAfter,
                                            drawingHeight: max(260, min(680, proxy.size.height - 288)),
                                            allowChecks: allowChecks, onCheck: onCheck, onLayout: onLayout)
                    }
                    .padding()
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("Full-screen iPhone mock")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

/// Stylized vector phone and generic home screen. Only the clipped toy
/// geometry reaches the renderer. No system screenshot, actual app contents,
/// private API, device-sized image or system change is part of this view.
private struct DisplayHomeCanvas: View {
    private struct IconSpec {
        let symbol: String
        let color: Color
        var ink: Color = .white
    }

    private static let grid: [IconSpec] = [
        .init(symbol: "message.fill", color: Color(red: 0.13, green: 0.76, blue: 0.34)),
        .init(symbol: "camera.fill", color: Color(red: 0.34, green: 0.39, blue: 0.46)),
        .init(symbol: "photo.fill", color: Color(red: 0.96, green: 0.76, blue: 0.34), ink: .white),
        .init(symbol: "calendar", color: Color(red: 0.95, green: 0.94, blue: 0.92), ink: Color(red: 0.86, green: 0.21, blue: 0.28)),
        .init(symbol: "map.fill", color: Color(red: 0.32, green: 0.71, blue: 0.49)),
        .init(symbol: "cloud.sun.fill", color: Color(red: 0.18, green: 0.54, blue: 0.94)),
        .init(symbol: "clock.fill", color: Color(red: 0.15, green: 0.17, blue: 0.22)),
        .init(symbol: "note.text", color: Color(red: 0.97, green: 0.75, blue: 0.16), ink: Color(red: 0.22, green: 0.19, blue: 0.10)),
        .init(symbol: "envelope.fill", color: Color(red: 0.18, green: 0.52, blue: 0.92)),
        .init(symbol: "music.note", color: Color(red: 0.93, green: 0.22, blue: 0.46)),
        .init(symbol: "book.fill", color: Color(red: 0.96, green: 0.50, blue: 0.18)),
        .init(symbol: "folder.fill", color: Color(red: 0.32, green: 0.64, blue: 0.93)),
        .init(symbol: "number", color: Color(red: 0.26, green: 0.28, blue: 0.32)),
        .init(symbol: "safari.fill", color: Color(red: 0.16, green: 0.55, blue: 0.92)),
        .init(symbol: "heart.fill", color: Color(red: 0.96, green: 0.90, blue: 0.92), ink: Color(red: 0.85, green: 0.19, blue: 0.39)),
        .init(symbol: "gearshape.fill", color: Color(red: 0.42, green: 0.47, blue: 0.54)),
        .init(symbol: "checkmark.circle.fill", color: Color(red: 0.45, green: 0.40, blue: 0.86)),
        .init(symbol: "creditcard.fill", color: Color(red: 0.22, green: 0.24, blue: 0.31)),
        .init(symbol: "newspaper.fill", color: Color(red: 0.94, green: 0.34, blue: 0.40)),
        .init(symbol: "bag.fill", color: Color(red: 0.17, green: 0.65, blue: 0.82)),
    ]

    private static let dock: [IconSpec] = [
        .init(symbol: "phone.fill", color: Color(red: 0.12, green: 0.76, blue: 0.34)),
        .init(symbol: "bubble.left.and.bubble.right.fill", color: Color(red: 0.14, green: 0.70, blue: 0.40)),
        .init(symbol: "safari.fill", color: Color(red: 0.18, green: 0.54, blue: 0.95)),
        .init(symbol: "music.note", color: Color(red: 0.93, green: 0.23, blue: 0.47)),
    ]

    let layout: DisplayHomeLayout
    let labels: [String]
    var onLayout: ((DisplayHomeLayout.Drawing) -> Void)? = nil

    var body: some View {
        GeometryReader { proxy in
            Canvas { context, canvasSize in
                guard let drawing = layout.drawing(maxWidth: Double(canvasSize.width),
                                                   maxHeight: Double(canvasSize.height)) else { return }
                let offset = CGPoint(x: (canvasSize.width - CGFloat(drawing.container.width)) / 2,
                                     y: (canvasSize.height - CGFloat(drawing.container.height)) / 2)
                func rect(_ frame: DisplayHomeLayout.Rect) -> CGRect {
                    CGRect(x: offset.x + CGFloat(frame.x), y: offset.y + CGFloat(frame.y),
                           width: CGFloat(frame.width), height: CGFloat(frame.height))
                }
                let body = rect(drawing.body), screen = rect(drawing.screen), viewport = rect(drawing.viewport)
                drawBody(body, screen: screen, context: context)
                let screenShape = Path(roundedRect: screen, cornerRadius: min(screen.width * 0.13, screen.height * 0.08))
                var glass = context
                glass.clip(to: screenShape)
                // Outside the fitted toy viewport is a tinted screen, not an
                // invented black-screen signal or device-compatibility result.
                glass.fill(Path(screen), with: .color(Color(red: 0.12, green: 0.18, blue: 0.29)))
                var sample = glass
                sample.clip(to: Path(viewport))
                drawWallpaper(in: viewport, context: sample)
                if let dock = drawing.dockBackground {
                    var c = sample
                    c.clip(to: Path(rect(dock.visibleFrame)))
                    let frame = dock.fullFrame.map(rect) ?? rect(dock.visibleFrame)
                    c.fill(Path(roundedRect: frame, cornerRadius: min(frame.width, frame.height) * 0.38),
                           with: .color(Color.white.opacity(0.23)))
                }
                for item in drawing.elements {
                    let visible = rect(item.fragment.visibleFrame)
                    var c = sample
                    c.clip(to: Path(visible))
                    if let frame = item.fragment.fullFrame {
                        drawElement(item.element, in: rect(frame), context: c)
                    } else {
                        // Extreme viewport: draw only the normal colored
                        // visible fragment, never a giant label or icon frame.
                        c.fill(Path(visible), with: .color(fragmentColor(item.element)))
                    }
                    if item.clipped {
                        let line = min(1.7, min(visible.width, visible.height) * 0.18)
                        if line > 0 {
                            sample.stroke(Path(visible.insetBy(dx: line / 2, dy: line / 2)),
                                          with: .color(Color.orange.opacity(0.96)), lineWidth: line)
                        }
                    }
                }
                drawIsland(in: screen, context: glass)
                context.stroke(screenShape, with: .color(Color.white.opacity(0.18)), lineWidth: 0.8)
            }
            .onAppear { notifyLayout(proxy.size) }
            .onChange(of: proxy.size) { size in notifyLayout(size) }
        }
        .accessibilityHidden(true)
    }

    private func notifyLayout(_ size: CGSize) {
        if let drawing = layout.drawing(maxWidth: Double(size.width), maxHeight: Double(size.height)) {
            onLayout?(drawing)
        }
    }

    private func drawBody(_ body: CGRect, screen: CGRect, context: GraphicsContext) {
        let metal = Color(red: 0.31, green: 0.32, blue: 0.36)
        if body.width >= 24 {
            let buttonWidth = max(1, body.width * 0.019)
            for fraction in [0.20, 0.30, 0.38] {
                let button = CGRect(x: body.minX - buttonWidth * 0.60, y: body.minY + body.height * fraction,
                                    width: buttonWidth, height: body.height * 0.055)
                context.fill(Path(roundedRect: button, cornerRadius: buttonWidth / 2), with: .color(metal))
            }
            let right = CGRect(x: body.maxX - buttonWidth * 0.35, y: body.minY + body.height * 0.31,
                               width: buttonWidth, height: body.height * 0.10)
            context.fill(Path(roundedRect: right, cornerRadius: buttonWidth / 2), with: .color(metal))
        }
        let radius = min(body.width * 0.145, body.height * 0.085)
        let outer = Path(roundedRect: body, cornerRadius: radius)
        context.fill(outer, with: .linearGradient(Gradient(colors: [
            Color(red: 0.57, green: 0.57, blue: 0.61), metal, Color(red: 0.12, green: 0.14, blue: 0.19)
        ]), startPoint: CGPoint(x: body.minX, y: body.minY), endPoint: CGPoint(x: body.maxX, y: body.maxY)))
        let inset = min(body.width, body.height) * 0.012
        let inner = body.insetBy(dx: inset, dy: inset)
        context.fill(Path(roundedRect: inner, cornerRadius: max(0, radius - inset)),
                     with: .color(Color(red: 0.035, green: 0.044, blue: 0.06)))
        context.stroke(outer, with: .color(Color.white.opacity(0.40)), lineWidth: min(1, body.width * 0.008))
    }

    private func drawWallpaper(in rect: CGRect, context: GraphicsContext) {
        context.fill(Path(rect), with: .linearGradient(Gradient(colors: [
            Color(red: 0.08, green: 0.15, blue: 0.37),
            Color(red: 0.19, green: 0.25, blue: 0.60),
            Color(red: 0.08, green: 0.50, blue: 0.54)
        ]), startPoint: CGPoint(x: rect.minX, y: rect.minY), endPoint: CGPoint(x: rect.maxX, y: rect.maxY)))
        let glow = CGRect(x: rect.minX - rect.width * 0.34, y: rect.minY + rect.height * 0.24,
                          width: rect.width * 1.24, height: rect.height * 0.55)
        context.fill(Path(ellipseIn: glow), with: .color(Color(red: 0.47, green: 0.37, blue: 0.82).opacity(0.32)))
        let wave = CGRect(x: rect.minX + rect.width * 0.25, y: rect.minY + rect.height * 0.62,
                          width: rect.width * 1.08, height: rect.height * 0.43)
        context.fill(Path(ellipseIn: wave), with: .color(Color(red: 0.20, green: 0.77, blue: 0.70).opacity(0.25)))
    }

    private func drawIsland(in screen: CGRect, context: GraphicsContext) {
        // Approximate silhouette only. Actual cutout/safe-area dimensions are
        // not inferred or used in the rectangular sample fit report.
        let pill = CGRect(x: screen.midX - screen.width * 0.145,
                          y: screen.minY + screen.height * 0.017,
                          width: screen.width * 0.29, height: screen.height * 0.031)
        context.fill(Path(roundedRect: pill, cornerRadius: pill.height / 2),
                     with: .color(Color(red: 0.015, green: 0.018, blue: 0.027)))
        let dot = pill.height * 0.27
        context.fill(Path(ellipseIn: CGRect(x: pill.maxX - pill.height * 0.50,
                                           y: pill.midY - dot / 2, width: dot, height: dot)),
                     with: .color(Color(red: 0.10, green: 0.13, blue: 0.21)))
    }

    private func fragmentColor(_ element: DisplayHomeLayout.Element) -> Color {
        switch element {
        case .app(let i): return Self.grid.indices.contains(i) ? Self.grid[i].color : .white
        case .dock(let i): return Self.dock.indices.contains(i) ? Self.dock[i].color : .white
        default: return .white.opacity(0.65)
        }
    }

    private func drawElement(_ element: DisplayHomeLayout.Element, in rect: CGRect, context: GraphicsContext) {
        switch element {
        case .time:
            drawText("9:41", in: rect, color: .white, weight: .semibold, maximum: 21, context: context)
        case .status:
            let gap = rect.width * 0.025
            let barWidth = rect.width * 0.052
            for index in 0..<4 {
                let height = rect.height * (0.20 + CGFloat(index) * 0.14)
                let bar = CGRect(x: rect.minX + CGFloat(index) * (barWidth + gap),
                                 y: rect.midY + rect.height * 0.28 - height,
                                 width: barWidth, height: height)
                context.fill(Path(roundedRect: bar, cornerRadius: barWidth * 0.28), with: .color(.white))
            }
            drawSymbol("wifi", in: CGRect(x: rect.minX + rect.width * 0.31, y: rect.minY,
                                          width: rect.width * 0.27, height: rect.height),
                       color: .white, fraction: 0.70, context: context)
            drawSymbol("battery.100", in: CGRect(x: rect.minX + rect.width * 0.60, y: rect.minY,
                                                 width: rect.width * 0.40, height: rect.height),
                       color: .white, fraction: 0.74, context: context)
        case .app(let index):
            guard Self.grid.indices.contains(index) else { return }
            drawIcon(Self.grid[index], label: labels.indices.contains(index) ? labels[index] : "App",
                     in: rect, context: context)
        case .dock(let index):
            guard Self.dock.indices.contains(index) else { return }
            drawIcon(Self.dock[index], label: nil, in: rect, context: context)
        case .pageDots:
            let dot = min(rect.height * 0.34, rect.width * 0.09)
            for i in 0..<3 {
                context.fill(Path(ellipseIn: CGRect(x: rect.midX + CGFloat(i - 1) * dot * 2.1 - dot / 2,
                                                   y: rect.midY - dot / 2, width: dot, height: dot)),
                             with: .color(Color.white.opacity(i == 1 ? 0.96 : 0.45)))
            }
        case .indicator:
            context.fill(Path(roundedRect: rect, cornerRadius: rect.height / 2), with: .color(Color.white.opacity(0.94)))
        }
    }

    private func drawIcon(_ spec: IconSpec, label: String?, in rect: CGRect, context: GraphicsContext) {
        let iconSize = min(rect.width * 0.91, rect.height * (label == nil ? 0.92 : 0.72))
        guard iconSize > 0 else { return }
        let tile = CGRect(x: rect.midX - iconSize / 2,
                          y: label == nil ? rect.midY - iconSize / 2 : rect.minY,
                          width: iconSize, height: iconSize)
        let path = Path(roundedRect: tile, cornerRadius: iconSize * 0.23)
        context.fill(path, with: .linearGradient(Gradient(colors: [spec.color, spec.color.opacity(0.84)]),
                                                startPoint: CGPoint(x: tile.minX, y: tile.minY),
                                                endPoint: CGPoint(x: tile.maxX, y: tile.maxY)))
        context.stroke(path, with: .color(Color.white.opacity(0.16)), lineWidth: min(0.9, iconSize * 0.018))
        drawSymbol(spec.symbol, in: tile, color: spec.ink, fraction: 0.48, context: context)
        if let label {
            let labelRect = CGRect(x: rect.minX, y: tile.maxY + rect.height * 0.025,
                                   width: rect.width, height: max(0, rect.maxY - tile.maxY - rect.height * 0.025))
            drawText(label, in: labelRect, color: .white, weight: .medium, maximum: 18, context: context)
        }
    }

    private func drawText(_ value: String, in rect: CGRect, color: Color,
                          weight: Font.Weight = .regular, maximum: CGFloat, context: GraphicsContext) {
        // Fit the actual resolved glyphs, not an estimated character width.
        // Measure the full label before the outer viewport clip. Thus short
        // and long labels fit at reference size; only genuine viewport crops
        // hide fragments in the candidate drawing.
        let available = CGSize(width: rect.width * 0.92, height: rect.height * 0.92)
        let measureLimit = CGSize(width: 4096, height: 4096)
        var pointSize = min(maximum, rect.height * 0.72)
        var c = context
        c.clip(to: Path(rect))
        for _ in 0..<4 {
            guard pointSize.isFinite, pointSize >= 2 else { return }
            let resolved = c.resolve(Text(value).font(.system(size: pointSize, weight: weight)).foregroundColor(color))
            let measured = resolved.measure(in: measureLimit)
            guard measured.width.isFinite, measured.height.isFinite,
                  measured.width > 0, measured.height > 0 else { return }
            if measured.width <= available.width && measured.height <= available.height {
                c.draw(resolved, at: CGPoint(x: rect.midX, y: rect.midY))
                return
            }
            pointSize *= min(0.90, min(available.width / measured.width, available.height / measured.height) * 0.94)
        }
    }

    private func drawSymbol(_ name: String, in rect: CGRect, color: Color,
                            fraction: CGFloat, context: GraphicsContext) {
        let pointSize = min(120, min(rect.width, rect.height) * fraction)
        guard pointSize >= 2 else { return }
        var c = context
        c.clip(to: Path(rect))
        c.draw(Text(Image(systemName: name)).font(.system(size: pointSize, weight: .semibold)).foregroundColor(color),
               at: CGPoint(x: rect.midX, y: rect.midY))
    }
}
