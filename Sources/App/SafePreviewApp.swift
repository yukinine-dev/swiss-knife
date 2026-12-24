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

@MainActor
private final class HarnessModel: ObservableObject {
    @Published var width = 390.0
    @Published var height = 844.0
    @Published var landscape = false
    @Published private(set) var status = "Preparing a synthetic local sample…"
    @Published private(set) var ready = false
    @Published private(set) var results: [String] = []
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
            status = "Verified synthetic sample opened."
        } catch {
            ready = false
            status = "Local sample blocked: \(error.localizedDescription)"
        }
    }

    private func apply(_ value: PreviewSample) {
        width = Double(value.width)
        height = Double(value.height)
    }

    func save() {
        guard ready, let harness else { return }
        do {
            apply(try harness.save(width: Int(width), height: Int(height)))
            status = "PASS: local synthetic sample saved and read back."
            append(status)
        } catch {
            ready = false
            status = "Save stopped: \(error.localizedDescription)"
            append(status)
        }
    }

    func reopen() {
        guard let harness else { open(); return }
        do {
            apply(try harness.reopen())
            ready = true
            status = "PASS: verified local sample reopened."
            append(status)
        } catch {
            ready = false
            status = "Reopen blocked: \(error.localizedDescription)"
            append(status)
        }
    }

    func run(_ body: (SyntheticHarness) throws -> String) {
        guard let harness else { return }
        do { status = try body(harness) }
        catch { status = "FAIL: \(error.localizedDescription)" }
        append(status)
    }

    private func append(_ result: String) {
        results.append(result)
        if results.count > 30 { results.removeFirst(results.count - 30) }
    }

    func makeReport() throws -> Data {
        struct Report: Encodable {
            let scope = "Synthetic app-local tests only. No iOS settings, device recovery, or system actions tested."
            let version = 1
            let width: Int
            let height: Int
            let results: [String]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(Report(width: Int(width), height: Int(height), results: results))
    }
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
                    Label("Isolated, offline test app", systemImage: "lock.shield")
                        .font(.headline)
                        .foregroundStyle(.green)
                    Text("No system settings, network, imports, or other apps. Only synthetic files in this app's own storage.")
                    Text(model.status)
                        .foregroundStyle(.secondary)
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
                        .disabled(!model.ready)
                        .accessibilityIdentifier("save-sample")
                    Button("Reopen saved sample") { model.reopen() }
                        .accessibilityIdentifier("reopen-sample")
                }
                Section("Safe fault simulations") {
                    Button("Artificial disk full") { model.run { try $0.testInsufficientSpace() } }
                    Button("Interrupted save / reopen / restore") { model.run { try $0.testInterruptedSave() } }
                    Button("Damaged synthetic data") { model.run { try $0.testDamagedAsset() } }
                    Button("Missing synthetic image") { model.run { try $0.testMissingAsset() } }
                    Button("Injected readback error") { model.run { try $0.testReadbackFailure() } }
                    Button("Local interrupted startup") { model.run { try $0.testLocalStartupJournal() } }
                    Text("Each case uses a separate synthetic test fixture. No real memory or disk exhaustion.")
                        .font(.footnote)
                }
                Section("Results") {
                    ForEach(Array(model.results.enumerated()), id: \.offset) { _, result in
                        Text(result).font(.footnote)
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
            .task { model.open() }
            .fileExporter(isPresented: $exporting, document: report, contentType: .json,
                          defaultFilename: "SwissKnife-Safe-Report") { result in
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
