import Foundation

/// No independent display recovery service has been validated for this release.
/// Engine readiness, a backup, or an in-process timer cannot grant admission.
nonisolated enum DisplayChangeAdmission {
    enum Failure: Error, Equatable { case independentRecoveryUnavailable }

    static var isAvailable: Bool { false }

    static func requireIndependentRecovery() throws {
        guard isAvailable else { throw Failure.independentRecoveryUnavailable }
    }
}
