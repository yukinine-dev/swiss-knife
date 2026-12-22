import Foundation
import SwiftUI

@MainActor
final class AppSafetyCoordinator: ObservableObject {
    nonisolated struct ImportRequest: Identifiable {
        let id = UUID()
        let url: URL
    }

    @Published private(set) var runtimeStarted = false
    @Published private(set) var needsRecovery = false
    @Published private(set) var storageError: String?
    @Published var message: String?
    @Published var pendingImport: ImportRequest?
    @Published private(set) var importBusy = false
    private(set) var didInitializeRuntime = false
    private(set) var startupValidated = false
    private var store: LaunchSafetyStore?
    private var previousRecord: LaunchSafetyRecord?
    private var journalURL: URL?

    init() {
        do {
            let support = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask,
                appropriateFor: nil, create: true
            )
            let url = support.appendingPathComponent("Safety", isDirectory: true)
                .appendingPathComponent("startup.json")
            journalURL = url
            let loaded = try LaunchSafetyStore(fileURL: url)
            previousRecord = loaded.record
            needsRecovery = loaded.record.needsRecovery
            store = loaded
        } catch {
            reportStorageFailure(error)
        }
    }

    func startNormalSession() {
        guard !runtimeStarted, storageError == nil, let store else { return }
        do {
            // Persist first, before constructing the normal UI or its shared manager.
            try store.beginSession()
            runtimeStarted = true
        } catch {
            reportStorageFailure(error)
        }
    }

    func claimRuntimeInitialization() -> Bool {
        guard runtimeStarted, !didInitializeRuntime, storageError == nil else { return false }
        didInitializeRuntime = true
        return true
    }

    func confirmStartup() {
        guard runtimeStarted, !startupValidated, storageError == nil, let store else { return }
        do {
            try store.confirmStartup()
            startupValidated = true
        } catch {
            reportStorageFailure(error)
        }
    }

    func enterBackground() {
        guard runtimeStarted, storageError == nil, let store else { return }
        do { try store.enterBackground() } catch { reportStorageFailure(error) }
    }

    func enterForeground() {
        guard runtimeStarted, storageError == nil, let store else { return }
        do { try store.enterForeground() } catch { reportStorageFailure(error) }
    }

    func requestRecovery() {
        needsRecovery = true
        guard let store, storageError == nil else { return }
        do {
            try store.requestRecovery()
            if runtimeStarted {
                message = RecoveryText.text("relaunch")
            }
        } catch {
            reportStorageFailure(error)
        }
    }

    var canResetJournal: Bool { journalURL != nil && !runtimeStarted }

    func resetJournal() {
        // Never reset the record of a live normal session.
        guard !runtimeStarted, let journalURL else { return }
        do {
            store = try LaunchSafetyStore.archiveAndReset(fileURL: journalURL)
            storageError = nil
            needsRecovery = true
            message = RecoveryText.text("journalReset")
        } catch {
            reportStorageFailure(error)
        }
    }

    func handleURL(_ url: URL) {
        if RecoveryURL.matches(url) {
            requestRecovery()
            return
        }
        guard url.isFileURL, ["passthm", "tendies"].contains(url.pathExtension.lowercased()) else {
            message = RecoveryText.text("unsupportedURL")
            return
        }
        guard runtimeStarted, storageError == nil else {
            message = RecoveryText.text("reopenImport")
            return
        }
        guard !importBusy, pendingImport == nil else {
            message = RecoveryText.text("importInProgress")
            return
        }
        pendingImport = ImportRequest(url: url)
    }

    func importPackage(_ url: URL) {
        guard runtimeStarted, storageError == nil, !importBusy else { return }
        importBusy = true
        let scoped = url.startAccessingSecurityScopedResource()
        Task {
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
                importBusy = false
            }
            do {
                let documents = try FileManager.default.url(
                    for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true
                )
                // Bounded streaming I/O off the main actor; no entire-package Data allocation.
                let destination = try await Task.detached(priority: .userInitiated) {
                    try SafePackageImport.copy(from: url, to: documents)
                }.value
                guard storageError == nil else {
                    message = RecoveryText.text("importSavedOnly")
                    return
                }
                // Existing feature notifications may apply a package immediately.
                // External file opens only save a copy; application is a separate user action.
                message = RecoveryText.text("importSaved") + "\n" + destination.lastPathComponent
            } catch {
                message = RecoveryText.text("importFailed") + "\n" + error.localizedDescription
            }
        }
    }

    func diagnostics() throws -> Data {
        let report = StartupDiagnosticReport(
            formatVersion: 1,
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
            operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString,
            previousSession: previousRecord, currentSession: store?.record,
            normalRuntimeStarted: runtimeStarted, appStartupValidated: startupValidated,
            journalError: storageError,
            scope: "App startup only. No system health, tweak rollback, or boot-loop recovery guarantee. No file contents or full application logs included."
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(report)
    }

    private func reportStorageFailure(_ error: Error) {
        storageError = error.localizedDescription
        needsRecovery = true
    }
}

private nonisolated struct StartupDiagnosticReport: Encodable {
    let formatVersion: Int
    let appVersion: String
    let operatingSystem: String
    let previousSession: LaunchSafetyRecord?
    let currentSession: LaunchSafetyRecord?
    let normalRuntimeStarted: Bool
    let appStartupValidated: Bool
    let journalError: String?
    let scope: String
}

/// Avoids the normal app's localization swizzling and manager initialization.
/// Recovery resources currently have Russian and English translations.
enum RecoveryText {
    static func text(_ key: String) -> String {
        let selected = UserDefaults.standard.string(forKey: "selectedAppLanguage") ?? ""
        let language = selected.isEmpty ? (Locale.preferredLanguages.first ?? "en") : selected
        let code = language.lowercased().hasPrefix("ru") ? "ru" : "en"
        let bundle = Bundle.main.path(forResource: code, ofType: "lproj")
            .flatMap(Bundle.init(path:)) ?? .main
        return bundle.localizedString(forKey: key, value: key, table: "Recovery")
    }
}
