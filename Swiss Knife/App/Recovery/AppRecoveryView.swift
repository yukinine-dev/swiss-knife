import SwiftUI
import UniformTypeIdentifiers

struct AppRecoveryView: View {
    @ObservedObject var safety: AppSafetyCoordinator
    @State private var confirmStart = false
    @State private var exporting = false
    @State private var confirmation: RecoveryConfirmation?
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
                Section(header: Text(RecoveryText.text("deviceRecovery"))) {
                    Text(RecoveryText.text("deviceGuideLimit"))
                    NavigationLink(RecoveryText.text("deviceGuideOpen"), destination: DeviceRecoveryGuideView())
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
                        .disabled(!safety.canStartNormally)

                        if safety.storageError != nil {
                            Button(RecoveryText.text("resetJournal")) { confirmation = .resetJournal }
                                .disabled(!safety.canResetJournal)
                        }
                    }
                }
                if !safety.runtimeStarted {
                    Section(header: Text(RecoveryText.text("draftRecovery"))) {
                        Text(RecoveryText.text("draftScope"))
                        if let error = safety.draftRecoveryError { Text(error).textSelection(.enabled) }
                        if safety.draftOperations.contains(where: { $0.state.unfinished }) {
                            Text(RecoveryText.text("unfinishedDraft"))
                        }
                        ForEach(safety.draftOperations.reversed().filter { $0.state != .reverted }) { record in
                            Button {
                                confirmation = .restoreDraft(record.id)
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(RecoveryText.text("restoreDraftVersion"))
                                    Text(record.createdAt, style: .date)
                                    Text(record.createdAt, style: .time)
                                    if record.state.unfinished { Text(RecoveryText.text("unfinished")) }
                                }
                            }
                            .disabled(safety.recoveryBusy)
                        }
                        Button(RecoveryText.text("exportDraftBackup")) { confirmation = .exportDraft }
                            .disabled(safety.recoveryBusy)
                        // A corrupt project or missing image may be detected by the
                        // editor even when the journal metadata is valid. Keep the
                        // verified archive/reset escape available with confirmation.
                        Button(RecoveryText.text("archiveDraftReset")) { confirmation = .archiveDraft }
                            .disabled(safety.recoveryBusy)
                        if safety.recoveryBusy { ProgressView() }
                    }
                }
            }
            .navigationTitle("Swiss Knife")
            .alert(RecoveryText.text("retryTitle"), isPresented: $confirmStart) {
                Button(RecoveryText.text("open")) { safety.startNormalSession() }
                Button(RecoveryText.text("cancel"), role: .cancel) {}
            } message: { Text(RecoveryText.text("retryMessage")) }
            .confirmationDialog(RecoveryText.text(confirmation?.titleKey ?? "notice"), isPresented: Binding(
                get: { confirmation != nil },
                set: { if !$0 { confirmation = nil } }
            ), titleVisibility: .visible, presenting: confirmation) { action in
                Button(RecoveryText.text(action.titleKey)) {
                    switch action {
                    case .resetJournal: safety.resetJournal()
                    case .restoreDraft(let id): safety.restoreDraft(id)
                    case .exportDraft: safety.exportDraftRecovery()
                    case .archiveDraft: safety.archiveDraftAndReset()
                    }
                }
                Button(RecoveryText.text("cancel"), role: .cancel) {}
            } message: { action in Text(RecoveryText.text(action.messageKey)) }
            .fileExporter(isPresented: $exporting, document: document,
                          contentType: .json, defaultFilename: "SwissKnife-startup-diagnostics") { result in
                if case .failure(let error) = result { safety.message = error.localizedDescription }
            }
        }
        .navigationViewStyle(.stack)
    }
}

/// Information only. Available before normal startup, even when the local
/// journal is blocked; this view does not perform device recovery.
private struct DeviceRecoveryGuideView: View {
    private var appleLocale: String {
        let selected = UserDefaults.standard.string(forKey: "selectedAppLanguage") ?? ""
        let language = selected.isEmpty ? (Locale.preferredLanguages.first ?? "en") : selected
        return language.lowercased().hasPrefix("ru") ? "ru-ru" : "en-us"
    }

    private func appleURL(_ path: String) -> URL {
        URL(string: "https://support.apple.com/\(appleLocale)/\(path)")!
    }

    var body: some View {
        List {
            Section(header: Text(RecoveryText.text("deviceGuideLimitTitle"))) {
                Text(RecoveryText.text("deviceGuideLimit"))
                Text(RecoveryText.text("deviceGuideExternal"))
            }
            Section(header: Text(RecoveryText.text("deviceGuideBackupTitle"))) {
                Text(RecoveryText.text("deviceGuideBackup"))
                Link(RecoveryText.text("deviceGuideBackupLink"), destination: appleURL("118426"))
            }
            Section(header: Text(RecoveryText.text("deviceGuideRestartTitle"))) {
                Text(RecoveryText.text("deviceGuideRestart"))
                Link(RecoveryText.text("deviceGuideRestartLink"), destination: appleURL("guide/iphone/iph8903c3ee6/ios"))
                Link(RecoveryText.text("deviceGuideBlackScreenLink"), destination: appleURL("116940"))
            }
            Section(header: Text(RecoveryText.text("deviceGuideUpdateTitle"))) {
                Text(RecoveryText.text("deviceGuideUpdate"))
                Link(RecoveryText.text("deviceGuideModeLink"), destination: appleURL("118106"))
                Link(RecoveryText.text("deviceGuideUpdateLink"), destination: appleURL("108969"))
            }
            Section(header: Text(RecoveryText.text("deviceGuideRestoreTitle"))) {
                Text(RecoveryText.text("deviceGuideRestore"))
                Text(RecoveryText.text("deviceGuideSupport"))
                Link(RecoveryText.text("deviceGuideSupportLink"), destination: URL(string: "https://support.apple.com/contact")!)
            }
        }
        .navigationTitle(RecoveryText.text("deviceGuideOpen"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private enum RecoveryConfirmation {
    case resetJournal, restoreDraft(UUID), exportDraft, archiveDraft

    var titleKey: String {
        switch self {
        case .resetJournal: return "resetJournal"
        case .restoreDraft: return "restoreDraftVersion"
        case .exportDraft: return "exportDraftBackup"
        case .archiveDraft: return "archiveDraftReset"
        }
    }

    var messageKey: String {
        switch self {
        case .resetJournal: return "resetMessage"
        case .restoreDraft: return "draftRestoreWarning"
        case .exportDraft: return "draftExportWarning"
        case .archiveDraft: return "archiveDraftResetWarning"
        }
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
