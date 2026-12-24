import Foundation

/// This revision deliberately ships without any display mutation capability.
/// No backup, preset, engine state, user preference or in-process timer can
/// authorize a system write or display-service restart.
nonisolated enum DisplayChangeAdmission {
    enum Operation: CaseIterable, Sendable {
        case changeResolution, restoreSystemBackup, restartDisplay, inspectSystemOverride
    }
    enum Failure: Error, Equatable { case independentRecoveryUnavailable }

    static var isAvailable: Bool { false }

    static func requireIndependentRecovery(_ operation: Operation = .changeResolution) throws {
        // There is no positive admission path in this build.
        throw Failure.independentRecoveryUnavailable
    }
}
