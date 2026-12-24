import XCTest
@testable import AppSafetyCore

final class SystemJournalFileStorageTests: XCTestCase {
    private var parent: URL!
    private var root: URL { parent.appendingPathComponent("system-recovery", isDirectory: true) }

    override func setUpWithError() throws {
        parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: parent) }

    private func readiness() -> SystemOperationJournal.Readiness {
        .init(operationID: UUID(), backupID: UUID(), recoverySessionID: UUID(),
              originalDigest: String(repeating: "a", count: 64), replacementDigest: String(repeating: "b", count: 64),
              configuration: .init(feature: "display", model: "test-model", osBuild: "test-build",
                                   applicationMethod: "test-writer", recoveryMethod: "test-service"),
              backupVerified: true, independentServiceReady: true)
    }

    func testProvisionPrepareAndReopenPreservesPendingState() throws {
        let storage = try SystemJournalFileStorage.provision(directory: root)
        let record = try SystemOperationJournal(storage: storage).prepare(readiness())
        let reopened = try SystemJournalFileStorage.openExisting(directory: root)
        XCTAssertEqual(try SystemOperationJournal(storage: reopened).pendingRecovery(), [record])
    }

    func testExistingRootCannotBeResetOrMissingJournalRecreated() throws {
        _ = try SystemJournalFileStorage.provision(directory: root)
        XCTAssertThrowsError(try SystemJournalFileStorage.provision(directory: root))
        try FileManager.default.removeItem(at: root.appendingPathComponent("journal.json"))
        XCTAssertThrowsError(try SystemJournalFileStorage.openExisting(directory: root))
        XCTAssertThrowsError(try SystemJournalFileStorage.provision(directory: root))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("journal.json").path))
    }

    func testCorruptJournalIsPreserved() throws {
        _ = try SystemJournalFileStorage.provision(directory: root)
        let path = root.appendingPathComponent("journal.json")
        let corrupt = Data("not a journal".utf8)
        try corrupt.write(to: path)
        XCTAssertThrowsError(try SystemJournalFileStorage.openExisting(directory: root))
        XCTAssertEqual(try Data(contentsOf: path), corrupt)
    }

    func testSymlinkJournalAndRootAreRejected() throws {
        _ = try SystemJournalFileStorage.provision(directory: root)
        let alias = parent.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root)
        XCTAssertThrowsError(try SystemJournalFileStorage.openExisting(directory: alias))
        let target = parent.appendingPathComponent("foreign.json")
        let content = Data("foreign data".utf8)
        try content.write(to: target)
        let path = root.appendingPathComponent("journal.json")
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createSymbolicLink(at: path, withDestinationURL: target)
        XCTAssertThrowsError(try SystemJournalFileStorage.openExisting(directory: root))
        XCTAssertEqual(try Data(contentsOf: target), content)
    }

    func testInterruptedWriteAtEachBoundaryBlocksReopenAndPreservesEvidence() throws {
        enum Injected: Error { case interruption }
        for stage in ["intentPersisted", "snapshotWritten", "journalReplaced", "journalVerified"] {
            let directory = parent.appendingPathComponent(stage)
            _ = try SystemJournalFileStorage.provision(directory: directory)
            let storage = try SystemJournalFileStorage.openExisting(directory: directory) { checkpoint in
                if checkpoint == stage { throw Injected.interruption }
            }
            XCTAssertThrowsError(try SystemOperationJournal(storage: storage).prepare(readiness()))
            XCTAssertThrowsError(try SystemJournalFileStorage.openExisting(directory: directory))
            XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("journal.uncertain").path))
            let retained = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            XCTAssertTrue(retained.contains("journal.json"))
            if stage == "snapshotWritten" { XCTAssertTrue(retained.contains(where: { $0.hasPrefix(".pending-") })) }
        }
    }

    func testDistinctInstancesShareTheSameFileLock() throws {
        let first = try SystemJournalFileStorage.provision(directory: root)
        let second = try SystemJournalFileStorage.openExisting(directory: root)
        try first.withExclusiveLock {
            XCTAssertThrowsError(try SystemOperationJournal(storage: second).prepare(readiness())) {
                XCTAssertEqual($0 as? SystemJournalError, .busy)
            }
        }
        XCTAssertNoThrow(try SystemOperationJournal(storage: second).prepare(readiness()))
    }

    func testForeignLockSymlinkDoesNotGetFollowed() throws {
        _ = try SystemJournalFileStorage.provision(directory: root)
        let target = parent.appendingPathComponent("foreign.lock")
        try Data("foreign lock".utf8).write(to: target)
        let lock = root.appendingPathComponent("journal.lock")
        try FileManager.default.removeItem(at: lock)
        try FileManager.default.createSymbolicLink(at: lock, withDestinationURL: target)
        XCTAssertThrowsError(try SystemJournalFileStorage.openExisting(directory: root))
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "foreign lock")
    }

    func testMissingLockCannotBeRecreatedWhileOldInstanceExists() throws {
        let storage = try SystemJournalFileStorage.provision(directory: root)
        let lock = root.appendingPathComponent("journal.lock")
        try FileManager.default.removeItem(at: lock)
        XCTAssertThrowsError(try SystemJournalFileStorage.openExisting(directory: root))
        XCTAssertThrowsError(try SystemOperationJournal(storage: storage).prepare(readiness()))
        XCTAssertFalse(FileManager.default.fileExists(atPath: lock.path))
    }

    func testInsufficientSpaceDoesNotAlterJournalOrReportSuccess() throws {
        _ = try SystemJournalFileStorage.provision(directory: root)
        let path = root.appendingPathComponent("journal.json")
        let before = try Data(contentsOf: path)
        let storage = try SystemJournalFileStorage.openExisting(directory: root, capacity: { _, required in
            XCTAssertGreaterThan(required, 64 * 1024 * 1024)
            throw FileSafetyError.insufficientSpace
        })
        XCTAssertThrowsError(try SystemOperationJournal(storage: storage).prepare(readiness())) {
            XCTAssertEqual($0 as? FileSafetyError, .insufficientSpace)
        }
        XCTAssertEqual(try Data(contentsOf: path), before)
        XCTAssertTrue(try SystemOperationJournal(storage: storage).records().isEmpty)
    }
}
