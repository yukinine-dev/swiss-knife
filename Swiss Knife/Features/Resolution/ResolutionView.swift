import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The display feature is read-only until independent recovery is proven.
/// No engine connection or system-setting access is needed to view this screen.
struct ResolutionView: View {
    init(mgr: SwissKnifeManager) {}

    @State private var backupStatus: ValidatedPlistBackup.Inspection = .missing
    @State private var document = DisplayBackupDocument()
    @State private var exporting = false
    @State private var message: String?

    private var reportedSize: String {
        let bounds = UIScreen.main.nativeBounds
        return "\(Int(bounds.width)) × \(Int(bounds.height))"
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
        .onAppear { refresh() }
        .fileExporter(isPresented: $exporting, document: document,
                      contentType: .propertyList, defaultFilename: "SwissKnife-display-backup-unverified") { result in
            if case .failure(let error) = result { message = error.localizedDescription }
        }
    }

    private func refresh() {
        backupStatus = ResolutionManager.shared.backupInspection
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
