import SwiftUI
import UniformTypeIdentifiers

struct AppRecoveryView: View {
    @ObservedObject var safety: AppSafetyCoordinator
    @State private var confirmStart = false
    @State private var confirmReset = false
    @State private var exporting = false
    @State private var document = SafetyReportDocument()

    var body: some View {
        NavigationView {
            List {
                Section {
                    Label(RecoveryText.text(safety.needsRecovery ? "recoveryTitle" : "launchTitle"),
                          systemImage: "shield.lefthalf.filled")
                        .font(.headline)
                    Text(RecoveryText.text(safety.runtimeStarted ? "relaunch" : "isolated"))
                    if safety.needsRecovery && !safety.runtimeStarted {
                        Text(RecoveryText.text("interrupted"))
                    }
                    Text(RecoveryText.text("limits"))
                        .foregroundColor(.secondary)
                }
                if let error = safety.storageError {
                    Section(header: Text(RecoveryText.text("storageError"))) {
                        Text(error).textSelection(.enabled)
                        Text(RecoveryText.text("storageBlocked"))
                    }
                }
                Section {
                    Button(RecoveryText.text("export")) {
                        do {
                            document = SafetyReportDocument(data: try safety.diagnostics())
                            exporting = true
                        } catch { safety.message = error.localizedDescription }
                    }
                    if !safety.runtimeStarted {
                        Button(RecoveryText.text("open")) {
                            if safety.needsRecovery { confirmStart = true }
                            else { safety.startNormalSession() }
                        }
                        .disabled(safety.storageError != nil)

                        if safety.storageError != nil {
                            Button(RecoveryText.text("resetJournal")) { confirmReset = true }
                                .disabled(!safety.canResetJournal)
                        }
                    }
                }
                Section(header: Text(RecoveryText.text("deviceRecovery"))) {
                    Text(RecoveryText.text("deviceInstructions"))
                    Link(RecoveryText.text("appleHelp"),
                         destination: URL(string: "https://support.apple.com/116940")!)
                }
            }
            .navigationTitle("Swiss Knife")
            .alert(RecoveryText.text("retryTitle"), isPresented: $confirmStart) {
                Button(RecoveryText.text("open")) { safety.startNormalSession() }
                Button(RecoveryText.text("cancel"), role: .cancel) {}
            } message: { Text(RecoveryText.text("retryMessage")) }
            .confirmationDialog(RecoveryText.text("resetJournal"), isPresented: $confirmReset,
                                titleVisibility: .visible) {
                Button(RecoveryText.text("resetJournal")) { safety.resetJournal() }
                Button(RecoveryText.text("cancel"), role: .cancel) {}
            } message: { Text(RecoveryText.text("resetMessage")) }
            .fileExporter(isPresented: $exporting, document: document,
                          contentType: .json, defaultFilename: "SwissKnife-startup-diagnostics") { result in
                if case .failure(let error) = result { safety.message = error.localizedDescription }
            }
        }
        .navigationViewStyle(.stack)
    }
}

nonisolated struct SafetyReportDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    var data = Data()

    init(data: Data = Data()) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
