import Foundation

/// Protocol metadata only. This module never reads or writes a system target.
/// A future independently installed service must verify snapshots and target state itself.
nonisolated struct SystemOperationRecord: Codable, Equatable, Sendable {
    enum Phase: String, Codable, CaseIterable, Sendable {
        case prepared, applying, awaitingConfirmation, committed, reverting, reverted, recoveryFailed

        var blocksNewOperation: Bool { self != .committed && self != .reverted }
    }

    let id: UUID
    let configuration: SystemRecoveryConfiguration
    let backupID: UUID
    let originalDigest: String
    let replacementDigest: String
    let recoverySessionID: UUID
    let createdAt: Date
    let confirmationDeadline: Date
    var phase: Phase
    var updatedAt: Date
    var failure: String?

    var isValid: Bool {
        let dates = [createdAt, updatedAt, confirmationDeadline].map(\.timeIntervalSince1970)
        let hashes = [originalDigest, replacementDigest]
        return configuration.isValid && dates.allSatisfy(\.isFinite) && updatedAt >= createdAt &&
            confirmationDeadline.timeIntervalSince(createdAt) == 30 &&
            hashes.allSatisfy { $0.utf8.count == 64 && $0.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } } &&
            (phase == .recoveryFailed ? failure?.isEmpty == false : failure == nil) &&
            (failure?.utf8.count ?? 0) <= 1024
    }
}

nonisolated enum SystemJournalError: Error, Equatable {
    case invalidJournal, storageFailure, busy, pendingOperation, invalidTransition
    case wrongOperation, confirmationExpired, invalidReadiness, capacityExceeded
}

/// All reads and writes take the same storage lock. No prune/reset/delete API exists:
/// retained backups remain referenced even after completion. This is separate from drafts.
nonisolated final class SystemOperationJournal {
    struct Readiness: Sendable {
        let operationID: UUID
        let backupID: UUID
        let recoverySessionID: UUID
        let originalDigest: String
        let replacementDigest: String
        let configuration: SystemRecoveryConfiguration
        let backupVerified: Bool
        let independentServiceReady: Bool
    }

    private struct Envelope: Codable {
        let schema: Int
        var records: [SystemOperationRecord]
    }

    private let storage: SystemJournalStorage
    private let now: () -> Date
    static let maximumBytes = 1024 * 1024
    static let maximumRecords = 128

    init(storage: SystemJournalStorage, now: @escaping () -> Date = Date.init) {
        self.storage = storage
        self.now = now
    }

    func records() throws -> [SystemOperationRecord] {
        try storage.withExclusiveLock { try load() }
    }

    func prepare(_ readiness: Readiness) throws -> SystemOperationRecord {
        try storage.withExclusiveLock {
            var records = try load()
            guard !records.contains(where: { $0.phase.blocksNewOperation }) else {
                throw SystemJournalError.pendingOperation
            }
            guard records.count < Self.maximumRecords else { throw SystemJournalError.capacityExceeded }
            guard readiness.backupVerified, readiness.independentServiceReady,
                  !records.contains(where: { $0.id == readiness.operationID || $0.backupID == readiness.backupID }) else {
                throw SystemJournalError.invalidReadiness
            }
            let date = now()
            let record = SystemOperationRecord(id: readiness.operationID, configuration: readiness.configuration,
                backupID: readiness.backupID, originalDigest: readiness.originalDigest,
                replacementDigest: readiness.replacementDigest, recoverySessionID: readiness.recoverySessionID,
                createdAt: date, confirmationDeadline: date.addingTimeInterval(30), phase: .prepared,
                updatedAt: date, failure: nil)
            guard record.isValid else { throw SystemJournalError.invalidReadiness }
            records.append(record)
            try persist(records)
            return record
        }
    }

    /// Persist applying BEFORE touching a target; persist awaitingConfirmation only after
    /// the independent service verifies the replacement. Callbacks here are not attestations.
    func advance(_ id: UUID, to phase: SystemOperationRecord.Phase, failure: String? = nil) throws {
        guard phase != .committed else { throw SystemJournalError.invalidTransition }
        try update(id) { record, date in
            let allowed: Bool
            switch (record.phase, phase) {
            case (.prepared, .applying), (.applying, .awaitingConfirmation),
                 (.prepared, .reverting), (.applying, .reverting),
                 (.awaitingConfirmation, .reverting), (.recoveryFailed, .reverting),
                 (.reverting, .reverted), (.reverting, .recoveryFailed): allowed = true
            default: allowed = false
            }
            guard allowed else { throw SystemJournalError.invalidTransition }
            if phase == .applying || phase == .awaitingConfirmation {
                guard date < record.confirmationDeadline else { throw SystemJournalError.confirmationExpired }
            }
            record.phase = phase
            record.failure = failure
        }
    }

    /// Internal protocol method, deliberately absent from RecoveryURL. An authenticated
    /// IPC transport and a fresh live-service check must precede its future use.
    func confirm(_ id: UUID, recoverySessionID: UUID) throws {
        try update(id) { record, date in
            guard record.recoverySessionID == recoverySessionID else { throw SystemJournalError.wrongOperation }
            guard record.phase == .awaitingConfirmation else { throw SystemJournalError.invalidTransition }
            guard date < record.confirmationDeadline else { throw SystemJournalError.confirmationExpired }
            record.phase = .committed
        }
    }

    /// Every unfinished phase needs independent inspection after reconnect/restart,
    /// including prepared (intent may be durable) and recoveryFailed (never success).
    func pendingRecovery() throws -> [SystemOperationRecord] {
        try records().filter { $0.phase.blocksNewOperation }
    }

    func referencedBackups() throws -> Set<UUID> { Set(try records().map(\.backupID)) }

    private func update(_ id: UUID, change: (inout SystemOperationRecord, Date) throws -> Void) throws {
        try storage.withExclusiveLock {
            var records = try load()
            guard let index = records.firstIndex(where: { $0.id == id }) else { throw SystemJournalError.wrongOperation }
            let date = now()
            // Clock rollback is ambiguous. Keep the durable state and require recovery.
            guard date >= records[index].updatedAt else { throw SystemJournalError.confirmationExpired }
            try change(&records[index], date)
            records[index].updatedAt = date
            guard records[index].isValid else { throw SystemJournalError.invalidTransition }
            try persist(records)
        }
    }

    private func load() throws -> [SystemOperationRecord] {
        guard let bytes = try storage.read(), bytes.count <= Self.maximumBytes,
              let envelope = try? JSONDecoder().decode(Envelope.self, from: bytes), envelope.schema == 1,
              envelope.records.count <= Self.maximumRecords,
              envelope.records.allSatisfy(\.isValid),
              Set(envelope.records.map(\.id)).count == envelope.records.count,
              Set(envelope.records.map(\.backupID)).count == envelope.records.count,
              envelope.records.filter({ $0.phase.blocksNewOperation }).count <= 1 else {
            throw SystemJournalError.invalidJournal
        }
        return envelope.records
    }

    private func persist(_ records: [SystemOperationRecord]) throws {
        let bytes = try JSONEncoder().encode(Envelope(schema: 1, records: records))
        guard bytes.count <= Self.maximumBytes else { throw SystemJournalError.capacityExceeded }
        try storage.writeDurably(bytes)
        guard try storage.read() == bytes else { throw SystemJournalError.storageFailure }
    }
}

/// Production storage must serialize the ENTIRE read/modify/write sequence across
/// processes, synchronize file and directory updates, and preserve evidence on failure.
nonisolated protocol SystemJournalStorage {
    func withExclusiveLock<T>(_ body: () throws -> T) throws -> T
    func read() throws -> Data?
    func writeDurably(_ data: Data) throws
}
