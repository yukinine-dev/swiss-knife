




import SwiftUI
import UIKit
import UniformTypeIdentifiers



let g_isunsupported: Bool = isunsupported()
var weonadebugbuild_pjbweouttahereexclamationmark: Bool = false



@main
struct SwissKnifeApp: App {
    @StateObject private var safety = AppSafetyCoordinator()

    var body: some Scene {
        WindowGroup {
            Group {
                if safety.runtimeStarted {
                    RunningSwissKnifeView(safety: safety)
                        .environmentObject(safety)
                        .disabled(safety.storageError != nil)
                        .overlay {
                            if safety.storageError != nil {
                                AppRecoveryView(safety: safety)
                            }
                        }
                } else {
                    AppRecoveryView(safety: safety)
                }
            }
            .onOpenURL { safety.handleURL($0) }
            .alert(RecoveryText.text("notice"), isPresented: Binding(
                get: { safety.message != nil },
                set: { if !$0 { safety.message = nil } }
            )) {
                Button(RecoveryText.text("ok"), role: .cancel) { safety.message = nil }
            } message: { Text(safety.message ?? "") }
        }
    }
}

/// Constructed only after a user starts a session and the startup journal is verified.
private struct RunningSwissKnifeView: View {
    @ObservedObject var safety: AppSafetyCoordinator
    @StateObject private var mgr = SwissKnifeManager.shared
    @Environment(\.scenePhase) private var scenePhase
    
    @AppStorage("selectedMethod") private var selectedMethod: method = .hybrid
    @AppStorage("keepAlive") private var keepalive: Bool = false
    @AppStorage("logsdisplaymode") private var logsdisplaymode: logsdisplaymode = .toolbar
    @AppStorage("selectedAppLanguage") private var selectedAppLanguage: String = ""
    
    private func prepareNormalRuntime() {
        guard safety.claimRuntimeInitialization() else { return }
        AppLocalization.bootstrap()

        #if DEBUG
        weonadebugbuild_pjbweouttahereexclamationmark = true
        #endif

        swizzleDocumentPicker()

        if keepalive {
            toggleka()
        }

        globallogger.capture()


        AirliftLoggerBridge.shared.setup()
        EscapeLogBridge.install()
        initializeKernelSubsystems()
    }
    
    var body: some View {
        ContentView()
            .id(selectedAppLanguage)
            .environment(\.locale, Locale(identifier: AppLocalization.selectedLanguageCode))
            .environmentObject(mgr)
            .overlay {
                if mgr.showrespring {
                    RespringView()
                        .brightness(-1.0)
                        .ignoresSafeArea()
                }
            }
            .sheet(isPresented: logsSheetBinding) {
                LogsView(logger: globallogger)
            }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                prepareNormalRuntime()
                do { try await Task.sleep(nanoseconds: 10_000_000_000) }
                catch { return }
                guard !Task.isCancelled, scenePhase == .active else { return }
                safety.confirmStartup()
            }
            .alert(item: $safety.pendingImport) { request in
                Alert(
                    title: Text(RecoveryText.text("importTitle")),
                    message: Text(RecoveryText.text("importMessage")),
                    primaryButton: .default(Text(RecoveryText.text("importAction"))) {
                        safety.importPackage(request.url)
                    },
                    secondaryButton: .cancel(Text(RecoveryText.text("cancel")))
                )
            }
            .overlay(alignment: .top) {
                if safety.importBusy {
                    ProgressView(RecoveryText.text("importInProgress"))
                        .padding().background(.regularMaterial).cornerRadius(12)
                }
            }

            .onChange(of: scenePhase) { newPhase in
                handleScenePhaseChange(newPhase)
            }
    }
}



private extension RunningSwissKnifeView {
    var logsSheetBinding: Binding<Bool> {
        Binding(
            get: { logsdisplaymode == .toolbar && mgr.showLogs },
            set: { mgr.showLogs = $0 }
        )
    }

    func initializeKernelSubsystems() {
        if !isunsupported() {
            init_offsets()
            offsets_init()
            mgr.hasOffsets = emergencyfixfunctiontobereplacedlateronquestionmark()
        }
        ExploitLog.info("Swiss Knife", "Запуск приложения. Движок: \(ExploitEngine.selected.rawValue), iOS \(ProcessInfo.processInfo.operatingSystemVersionString).", category: .app)
    }

    func handleScenePhaseChange(_ phase: ScenePhase) {
        switch phase {
        case .inactive, .background:
            if phase == .background { safety.enterBackground() }
            if mgr.showrespring {
                mgr.cancelRespringWatchdog()
            }
            handleBackgroundTransition()
            globallogger.stopcapture()
        case .active:
            safety.enterForeground()
            if mgr.showrespring {
                mgr.dismissRespringOverlay()
            }
            globallogger.capture()
        @unknown default:
            break
        }
    }

    func handleBackgroundTransition() {
        guard mgr.rcready else { return }
        let keepSpringBoardRemoteCallAlive = UserDefaults.standard.bool(forKey: "keepSpringBoardRemoteCallAliveIOS16")
        if isIOS16() && keepSpringBoardRemoteCallAlive {
            return
        }

        var bgTask: UIBackgroundTaskIdentifier = .invalid

        bgTask = UIApplication.shared.beginBackgroundTask(withName: "RemoteCallCleanup") {
            endBackgroundTask(&bgTask)
        }

        mgr.rcdestroy {
            self.endBackgroundTask(&bgTask)
        }
    }

    func endBackgroundTask(_ task: inout UIBackgroundTaskIdentifier) {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }

    func swizzleDocumentPicker() {
        guard let fixMethod = class_getInstanceMethod(
            UIDocumentPickerViewController.self,
            #selector(UIDocumentPickerViewController.fix_init(forOpeningContentTypes:asCopy:))
        ),
        let origMethod = class_getInstanceMethod(
            UIDocumentPickerViewController.self,
            #selector(UIDocumentPickerViewController.init(forOpeningContentTypes:asCopy:))
        ) else { return }

        method_exchangeImplementations(origMethod, fixMethod)
    }
}



extension UIDocumentPickerViewController {
    @objc func fix_init(forOpeningContentTypes contentTypes: [UTType], asCopy: Bool) -> UIDocumentPickerViewController {
        return fix_init(forOpeningContentTypes: contentTypes, asCopy: true)
    }
}



extension String: @retroactive Error {}
