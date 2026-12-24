import Foundation

/// A test result applies to one exact configuration, never an engine's version range.
nonisolated struct SystemRecoveryConfiguration: Codable, Equatable, Hashable, Sendable {
    let feature: String
    let model: String
    let osBuild: String
    let applicationMethod: String
    let recoveryMethod: String

    var isValid: Bool {
        [feature, model, osBuild, applicationMethod, recoveryMethod].allSatisfy {
            !$0.isEmpty && $0.utf8.count <= 256 && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines) &&
            !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        }
    }
}

nonisolated struct SystemRecoveryEvidence: Codable, Equatable, Sendable {
    enum Scenario: String, Codable, CaseIterable, Sendable {
        case appTermination, appSuspension, respring, reboot, recoveryServiceUnavailable
        case insufficientSpace, corruptJournal, corruptBackup, duplicateOperation
        case rollbackFailure, concurrentTargetChange
    }

    let configuration: SystemRecoveryConfiguration
    let reportURL: URL
    let testedAt: Date
    let passedScenarios: Set<Scenario>
    let independentRecoveryVerified: Bool
    let earlyBootRecoveryVerified: Bool

    var isComplete: Bool {
        configuration.isValid && reportURL.scheme == "https" && reportURL.host?.isEmpty == false &&
        reportURL.user == nil && reportURL.password == nil && testedAt.timeIntervalSince1970.isFinite &&
        passedScenarios == Set(Scenario.allCases) && independentRecoveryVerified && earlyBootRecoveryVerified
    }
}

/// Reviewed source data only. Do not populate from preferences, URLs or package imports.
/// Complete evidence is necessary, but cannot itself install or attest a live recovery service.
nonisolated enum SystemRecoveryMatrix {
    static let reviewed: [SystemRecoveryEvidence] = []

    static func evidence(for configuration: SystemRecoveryConfiguration,
                         in reviewed: [SystemRecoveryEvidence] = reviewed) -> SystemRecoveryEvidence? {
        let matches = reviewed.filter { $0.configuration == configuration }
        guard configuration.isValid, matches.count == 1, let evidence = matches.first,
              evidence.isComplete else { return nil }
        return evidence
    }
}
