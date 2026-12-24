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
            status = "Verified v2 synthetic sample opened."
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
            let scope = "Synthetic app-local tests only. No iOS settings, device recovery, or system actions tested."
            let version = 2
            let appVersion = "2.0"
            let appLocalSource = "b4958a3cb8f282c6fe9ae15d014934e6c6490aa9"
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
    func runSimulatorSmokeIfRequested() {
        guard ProcessInfo.processInfo.arguments.contains("--safe-preview-smoke") else { return }
        run("disk-full") { try $0.testInsufficientSpace() }
        run("interrupted-save") { try $0.testInterruptedSave() }
        run("damaged-data") { try $0.testDamagedAsset() }
        run("missing-image") { try $0.testMissingAsset() }
        run("readback-error") { try $0.testReadbackFailure() }
        run("interrupted-startup") { try $0.testLocalStartupJournal() }
        run("stale-editor") { try $0.testStaleEditor() }
        run("same-size-png") { try $0.testSameSizeImageSubstitution() }
        run("legacy-draft") { try $0.testLegacyDraft() }
        do {
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true)
            let output = support.appendingPathComponent("SwissKnifeSafePreview/SimulatorSmokeReport.json")
            try makeReport().write(to: output, options: .atomic)
        } catch { record("simulator-report", passed: false, detail: error.localizedDescription) }
    }
    #endif

}

private struct SafetyHarnessView: View {
    @StateObject private var model = HarnessModel()
    @State private var exporting = false
    @State private var report = ReportDocument()
    @State private var exportError: String?
    private var previewWidth: Double { model.landscape ? model.height : model.width }
    private var previewHeight: Double { model.landscape ? model.width : model.height }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label("Isolated, offline test app • v2.0", systemImage: "lock.shield")
                        .font(.headline)
                        .foregroundStyle(.green)
                    Text("No system settings, network, imports, or other apps. Only synthetic files in this app's own storage. Version 2 uses a separate synthetic folder; the old v1 sample is not migrated.")
                    Text(model.status)
                        .foregroundStyle(model.hasFailure ? Color.red : Color.secondary)
                        .accessibilityIdentifier("harness-status")
                }
                Section("Local preview") {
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
                    Text("Only the drawing above changes; these numbers are not applied to iOS.")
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
                Section("New integrity checks • v2") {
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
                model.runSimulatorSmokeIfRequested()
                #endif
            }
            .fileExporter(isPresented: $exporting, document: report, contentType: .json,
                          defaultFilename: "SwissKnife-Safe-v2-Report") { result in
                if case .failure(let error) = result { exportError = error.localizedDescription }
            }
            .alert("Export error", isPresented: Binding(
                get: { exportError != nil }, set: { if !$0 { exportError = nil } }
            )) {
                Button("OK") { exportError = nil }
            } message: { Text(exportError ?? "") }
        }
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
