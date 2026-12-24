import XCTest
@testable import AppSafetyCore

final class SystemOperationJournalTests: XCTestCase {
    private final class MemoryStorage: SystemJournalStorage {
        var data: Data? = Data("{\"schema\":1,\"records\":[]}".utf8)
        var failWrite = false
        var corruptWrite = false
        private let lock = NSLock()
        func withExclusiveLock<T>(_ body: () throws -> T) throws -> T {
            guard lock.try() else { throw SystemJournalError.busy }
            defer { lock.unlock() }
            return try body()
        }
        func read() throws -> Data? { data }
        func writeDurably(_ data: Data) throws {
            if failWrite { throw SystemJournalError.storageFailure }
            self.data = corruptWrite ? Data("broken".utf8) : data
        }
    }

    private let configuration = SystemRecoveryConfiguration(feature: "display", model: "test-model", osBuild: "test-build",
        applicationMethod: "test-writer", recoveryMethod: "test-service")
    private func readiness(id: UUID = UUID(), backup: UUID = UUID(), verified: Bool = true,
                           ready: Bool = true) -> SystemOperationJournal.Readiness {
        .init(operationID: id, backupID: backup, recoverySessionID: UUID(),
              originalDigest: String(repeating: "a", count: 64), replacementDigest: String(repeating: "b", count: 64),
              configuration: configuration, backupVerified: verified, independentServiceReady: ready)
    }
    private func journal(_ storage: MemoryStorage, at date: Date = Date(timeIntervalSince1970: 100)) -> SystemOperationJournal {
        SystemOperationJournal(storage: storage, now: { date })
    }

    func testFullConfirmationPersistsAndRetainsBackup() throws {
        let storage = MemoryStorage()
        let journal = journal(storage)
        let ready = readiness()
        let record = try journal.prepare(ready)
        try journal.advance(record.id, to: .applying)
        try journal.advance(record.id, to: .awaitingConfirmation)
        try journal.confirm(record.id, recoverySessionID: ready.recoverySessionID)
        XCTAssertEqual(try self.journal(storage).records().first?.phase, .committed)
        XCTAssertTrue(try journal.pendingRecovery().isEmpty)
        XCTAssertEqual(try journal.referencedBackups(), [ready.backupID])
        XCTAssertNoThrow(try journal.prepare(readiness()))
    }

    func testEveryPendingPhaseBlocksAnotherOperationAfterReopen() throws {
        for phase in SystemOperationRecord.Phase.allCases where phase.blocksNewOperation {
            let storage = MemoryStorage()
            let journal = journal(storage)
            let record = try journal.prepare(readiness())
            if [.applying, .awaitingConfirmation].contains(phase) { try journal.advance(record.id, to: .applying) }
            if phase == .awaitingConfirmation { try journal.advance(record.id, to: phase) }
            if [.reverting, .recoveryFailed].contains(phase) { try journal.advance(record.id, to: .reverting) }
            if phase == .recoveryFailed { try journal.advance(record.id, to: phase, failure: "Synthetic restore failure") }
            let reopened = self.journal(storage)
            XCTAssertEqual(try reopened.pendingRecovery().first?.phase, phase)
            XCTAssertThrowsError(try reopened.prepare(readiness())) { XCTAssertEqual($0 as? SystemJournalError, .pendingOperation) }
            XCTAssertEqual(try reopened.referencedBackups(), [record.backupID])
        }
    }

    func testMissingReadinessNeverPrepares() throws {
        let journal = journal(MemoryStorage())
        for ready in [readiness(verified: false), readiness(ready: false)] {
            XCTAssertThrowsError(try journal.prepare(ready))
        }
        XCTAssertTrue(try journal.records().isEmpty)
    }

    func testConfirmationRequiresExactOperationAndRecoverySession() throws {
        let journal = journal(MemoryStorage())
        let record = try journal.prepare(readiness())
        try journal.advance(record.id, to: .applying)
        try journal.advance(record.id, to: .awaitingConfirmation)
        XCTAssertThrowsError(try journal.confirm(UUID(), recoverySessionID: record.recoverySessionID))
        XCTAssertThrowsError(try journal.confirm(record.id, recoverySessionID: UUID()))
        XCTAssertEqual(try journal.pendingRecovery().first?.phase, .awaitingConfirmation)
    }

    func testThirtySecondDeadlineCannotBeExtended() throws {
        let storage = MemoryStorage()
        let journal = journal(storage)
        let record = try journal.prepare(readiness())
        try journal.advance(record.id, to: .applying)
        try journal.advance(record.id, to: .awaitingConfirmation)
        let expired = self.journal(storage, at: Date(timeIntervalSince1970: 130))
        XCTAssertThrowsError(try expired.confirm(record.id, recoverySessionID: record.recoverySessionID)) {
            XCTAssertEqual($0 as? SystemJournalError, .confirmationExpired)
        }
        try expired.advance(record.id, to: .reverting)
        try expired.advance(record.id, to: .reverted)
        XCTAssertEqual(try expired.records().first?.confirmationDeadline, Date(timeIntervalSince1970: 130))
    }

    func testClockRollbackFailsClosed() throws {
        let storage = MemoryStorage()
        let record = try journal(storage).prepare(readiness())
        XCTAssertThrowsError(try journal(storage, at: Date(timeIntervalSince1970: 99)).advance(record.id, to: .applying))
        XCTAssertEqual(try journal(storage).records().first?.phase, .prepared)
    }

    func testIllegalPhaseChangesDoNotAlterDurableRecord() throws {
        let storage = MemoryStorage()
        let journal = journal(storage)
        let record = try journal.prepare(readiness())
        let original = storage.data
        for phase in [SystemOperationRecord.Phase.committed, .awaitingConfirmation, .reverted, .recoveryFailed, .prepared] {
            XCTAssertThrowsError(try journal.advance(record.id, to: phase))
            XCTAssertEqual(storage.data, original)
        }
        XCTAssertThrowsError(try journal.confirm(record.id, recoverySessionID: record.recoverySessionID))
    }

    func testFailedRecoveryCanOnlyRetryThroughReverting() throws {
        let journal = journal(MemoryStorage())
        let record = try journal.prepare(readiness())
        try journal.advance(record.id, to: .reverting)
        XCTAssertThrowsError(try journal.advance(record.id, to: .recoveryFailed))
        try journal.advance(record.id, to: .recoveryFailed, failure: "Synthetic failure")
        XCTAssertThrowsError(try journal.advance(record.id, to: .reverted))
        try journal.advance(record.id, to: .reverting)
        try journal.advance(record.id, to: .reverted)
        XCTAssertNil(try journal.records().first?.failure)
    }

    func testFailedWriteDoesNotAdvanceAndCorruptReadbackBlocks() throws {
        let storage = MemoryStorage()
        let journal = journal(storage)
        let record = try journal.prepare(readiness())
        storage.failWrite = true
        XCTAssertThrowsError(try journal.advance(record.id, to: .applying))
        XCTAssertEqual(try journal.records().first?.phase, .prepared)
        storage.failWrite = false
        storage.corruptWrite = true
        XCTAssertThrowsError(try journal.advance(record.id, to: .applying))
        XCTAssertThrowsError(try self.journal(storage).prepare(readiness()))
    }

    func testMissingCorruptOversizedAndUnknownSchemaAreNotEmpty() {
        for data: Data? in [nil, Data(), Data("{}".utf8), Data("{\"schema\":2,\"records\":[]}".utf8),
                           Data(repeating: 32, count: SystemOperationJournal.maximumBytes + 1)] {
            let storage = MemoryStorage()
            storage.data = data
            XCTAssertThrowsError(try journal(storage).records())
            XCTAssertThrowsError(try journal(storage).prepare(readiness()))
            XCTAssertEqual(storage.data, data)
        }
    }

    func testDuplicateCompletedOperationAndBackupCannotBeReused() throws {
        let journal = journal(MemoryStorage())
        let ready = readiness()
        let record = try journal.prepare(ready)
        try journal.advance(record.id, to: .reverting)
        try journal.advance(record.id, to: .reverted)
        XCTAssertThrowsError(try journal.prepare(readiness(id: ready.operationID)))
        XCTAssertThrowsError(try journal.prepare(readiness(backup: ready.backupID)))
    }

    func testStorageLockRejectsOverlappingJournalInstances() throws {
        let storage = MemoryStorage()
        try storage.withExclusiveLock {
            XCTAssertThrowsError(try journal(storage).prepare(readiness())) { XCTAssertEqual($0 as? SystemJournalError, .busy) }
        }
    }

    func testStructurallyValidJSONWithInvalidRecordsFailsClosed() throws {
        let storage = MemoryStorage()
        _ = try journal(storage).prepare(readiness())
        let original = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(storage.data)) as? [String: Any])
        let record = try XCTUnwrap((original["records"] as? [[String: Any]])?.first)
        var variants: [[[String: Any]]] = []
        for (field, value) in [("originalDigest", "bad" as Any), ("replacementDigest", String(repeating: "A", count: 64) as Any),
                               ("confirmationDeadline", 0 as Any), ("updatedAt", -1_000_000_000 as Any),
                               ("phase", "unknown" as Any), ("failure", "unexpected error" as Any)] {
            var changed = record
            changed[field] = value
            variants.append([changed])
        }
        variants.append([record, record])
        var another = record
        another["id"] = UUID().uuidString
        another["backupID"] = UUID().uuidString
        variants.append([record, another]) // Two independent pending operations are invalid.
        for records in variants {
            var payload = original
            payload["records"] = records
            storage.data = try JSONSerialization.data(withJSONObject: payload)
            let before = storage.data
            XCTAssertThrowsError(try journal(storage).records())
            XCTAssertThrowsError(try journal(storage).prepare(readiness()))
            XCTAssertEqual(storage.data, before)
        }
    }

    func testRetentionLimitBlocksWithoutDroppingBackups() throws {
        let storage = MemoryStorage()
        let journal = journal(storage)
        let record = try journal.prepare(readiness())
        try journal.advance(record.id, to: .reverting)
        try journal.advance(record.id, to: .reverted)
        var payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(storage.data)) as? [String: Any])
        let template = try XCTUnwrap((payload["records"] as? [[String: Any]])?.first)
        let records = (0..<SystemOperationJournal.maximumRecords).map { _ -> [String: Any] in
            var copy = template
            copy["id"] = UUID().uuidString
            copy["backupID"] = UUID().uuidString
            return copy
        }
        payload["records"] = records
        storage.data = try JSONSerialization.data(withJSONObject: payload)
        let before = storage.data
        XCTAssertThrowsError(try journal.prepare(readiness())) { XCTAssertEqual($0 as? SystemJournalError, .capacityExceeded) }
        XCTAssertEqual(storage.data, before)
        XCTAssertEqual(try journal.referencedBackups().count, SystemOperationJournal.maximumRecords)
    }
}
