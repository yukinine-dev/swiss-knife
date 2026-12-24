import XCTest
@testable import SafePreviewCore

final class LaunchSafetyStoreTests: XCTestCase {
    private var directory: URL!
    private var journal: URL { directory.appendingPathComponent("startup.json") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    func testFreshInstallDoesNotNeedRecovery() throws {
        let store = try LaunchSafetyStore(fileURL: journal)
        XCTAssertFalse(store.record.needsRecovery)
        XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path))
    }

    func testInterruptedStartupSurvivesProcessRestart() throws {
        let store = try LaunchSafetyStore(fileURL: journal)
        try store.beginSession()
        let reloaded = try LaunchSafetyStore(fileURL: journal)
        XCTAssertEqual(reloaded.record.phase, .starting)
        XCTAssertTrue(reloaded.record.needsRecovery)
    }

    func testBackgroundBeforeStartupValidationIsStillUnresolved() throws {
        let store = try LaunchSafetyStore(fileURL: journal)
        try store.beginSession()
        try store.enterBackground()
        XCTAssertEqual(try LaunchSafetyStore(fileURL: journal).record.phase, .starting)
    }

    func testValidatedSessionInBackgroundDoesNotReportACrash() throws {
        let store = try LaunchSafetyStore(fileURL: journal)
        try store.beginSession()
        try store.confirmStartup()
        try store.enterBackground()
        XCTAssertFalse(try LaunchSafetyStore(fileURL: journal).record.needsRecovery)
        try store.enterForeground()
        XCTAssertTrue(try LaunchSafetyStore(fileURL: journal).record.needsRecovery)
    }

    func testRequestedRecoverySurvivesLifecycleEvents() throws {
        let store = try LaunchSafetyStore(fileURL: journal)
        try store.beginSession()
        try store.requestRecovery()
        try store.confirmStartup()
        try store.enterBackground()
        try store.enterForeground()
        try store.enterBackground()
        XCTAssertTrue(try LaunchSafetyStore(fileURL: journal).record.recoveryRequested)
        let priorSession = store.record.sessionID
        try store.beginSession()
        XCTAssertFalse(store.record.recoveryRequested)
        XCTAssertNotEqual(store.record.sessionID, priorSession)
    }

    func testDamagedJournalIsNotOverwrittenOnRead() throws {
        let broken = Data("not json".utf8)
        try broken.write(to: journal)
        XCTAssertThrowsError(try LaunchSafetyStore(fileURL: journal))
        XCTAssertEqual(try Data(contentsOf: journal), broken)
    }

    func testFutureSchemaIsNotSilentlyAccepted() throws {
        var record = LaunchSafetyRecord()
        record.schemaVersion = 99
        let data = try JSONEncoder().encode(record)
        try data.write(to: journal)
        XCTAssertThrowsError(try LaunchSafetyStore(fileURL: journal))
        XCTAssertEqual(try Data(contentsOf: journal), data)
    }

    func testMalformedSessionAndOversizedJournalFailClosed() throws {
        var record = LaunchSafetyRecord()
        record.phase = .starting
        XCTAssertThrowsError(try LaunchSafetyStore.decode(JSONEncoder().encode(record)))
        try Data(repeating: 32, count: 65537).write(to: journal)
        XCTAssertThrowsError(try LaunchSafetyStore(fileURL: journal))
    }

    func testWriteFailureDoesNotAdvanceSession() throws {
        let store = try LaunchSafetyStore(read: { nil }, write: { _ in
            throw CocoaError(.fileWriteOutOfSpace)
        })
        XCTAssertThrowsError(try store.beginSession())
        XCTAssertEqual(store.record.phase, .idle)
        XCTAssertNil(store.record.sessionID)
    }

    func testReadbackFailureDoesNotReportSuccessfulWrite() throws {
        let store = try LaunchSafetyStore(read: { nil }, write: { _ in })
        XCTAssertThrowsError(try store.beginSession())
        XCTAssertEqual(store.record.phase, .idle)
    }

    func testLifecycleWriteFailurePreservesUnfinishedMarker() throws {
        var bytes: Data?
        var failWrites = false
        let store = try LaunchSafetyStore(read: { bytes }, write: { data in
            if failWrites { throw CocoaError(.fileWriteOutOfSpace) }
            bytes = data
        })
        try store.beginSession()
        try store.confirmStartup()
        failWrites = true
        XCTAssertThrowsError(try store.enterBackground())
        XCTAssertTrue(store.record.needsRecovery)
        XCTAssertEqual(try LaunchSafetyStore.decode(XCTUnwrap(bytes)).phase, .foreground)
    }

    func testExplicitResetPreservesCorruptBytesAndStaysInRecovery() throws {
        let broken = Data("damaged original".utf8)
        try broken.write(to: journal)
        let reset = try LaunchSafetyStore.archiveAndReset(fileURL: journal)
        let archives = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasSuffix(".previous.json") }
        XCTAssertEqual(archives.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(archives.first)), broken)
        XCTAssertTrue(reset.record.needsRecovery)
        XCTAssertTrue(try LaunchSafetyStore(fileURL: journal).record.recoveryRequested)
    }

    func testFileInPlaceOfStorageDirectoryFailsClosed() throws {
        let blocked = directory.appendingPathComponent("blocked")
        try Data("occupied".utf8).write(to: blocked)
        XCTAssertThrowsError(try LaunchSafetyStore(fileURL: blocked.appendingPathComponent("startup.json")))
    }

    func testSymlinkJournalIsRejectedWithoutTouchingTarget() throws {
        let target = directory.appendingPathComponent("target.json")
        let bytes = try JSONEncoder().encode(LaunchSafetyRecord())
        try bytes.write(to: target)
        try FileManager.default.createSymbolicLink(at: journal, withDestinationURL: target)
        XCTAssertThrowsError(try LaunchSafetyStore(fileURL: journal))
        XCTAssertEqual(try Data(contentsOf: target), bytes)
    }

    func testResetRejectsNonRegularJournalWithoutChangingIt() throws {
        try FileManager.default.createDirectory(at: journal, withIntermediateDirectories: true)
        let child = journal.appendingPathComponent("keep.txt")
        try Data([1]).write(to: child)
        XCTAssertThrowsError(try LaunchSafetyStore.archiveAndReset(fileURL: journal))
        XCTAssertEqual(try Data(contentsOf: child), Data([1]))
    }

    func testJournalWritesDoNotFollowSymlinkDirectory() throws {
        let real = directory.appendingPathComponent("real")
        let linked = directory.appendingPathComponent("linked")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: real)
        let store = try LaunchSafetyStore(fileURL: linked.appendingPathComponent("startup.json"))
        XCTAssertThrowsError(try store.beginSession())
        XCTAssertFalse(FileManager.default.fileExists(atPath: real.appendingPathComponent("startup.json").path))
    }


    func testStaleStoreCannotOverwriteNewSession() throws {
        let first = try LaunchSafetyStore(fileURL: journal)
        let stale = try LaunchSafetyStore(fileURL: journal)
        try first.beginSession()
        let current = try Data(contentsOf: journal)
        XCTAssertThrowsError(try stale.beginSession())
        XCTAssertEqual(try Data(contentsOf: journal), current)
        XCTAssertEqual(stale.record.phase, .idle)
    }

    func testLoadedStoreCannotOverwriteDamagedJournal() throws {
        let store = try LaunchSafetyStore(fileURL: journal)
        try store.beginSession()
        let damaged = Data("damaged newer journal".utf8)
        try damaged.write(to: journal, options: .atomic)
        XCTAssertThrowsError(try store.confirmStartup())
        XCTAssertEqual(try Data(contentsOf: journal), damaged)
        XCTAssertEqual(store.record.phase, .starting)
    }

    func testDanglingJournalLinkIsNotTreatedAsFreshInstallOrReset() throws {
        let missing = directory.appendingPathComponent("missing.json")
        try FileManager.default.createSymbolicLink(at: journal, withDestinationURL: missing)
        XCTAssertThrowsError(try LaunchSafetyStore(fileURL: journal))
        XCTAssertThrowsError(try LaunchSafetyStore.archiveAndReset(fileURL: journal))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: journal.path), missing.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
    }

    func testArchiveCorruptionDoesNotResetOriginal() throws {
        let original = Data("damaged data".utf8)
        try original.write(to: journal)
        XCTAssertThrowsError(try LaunchSafetyStore.archiveAndReset(fileURL: journal, checkpoint: { staging in
            try Data(repeating: 0, count: original.count).write(to: staging)
        }))
        XCTAssertEqual(try Data(contentsOf: journal), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["startup.json"])
    }

    func testJournalEditDuringArchiveDoesNotOverwriteNewData() throws {
        try Data("damaged original".utf8).write(to: journal)
        let newer = Data("newer damaged data".utf8)
        XCTAssertThrowsError(try LaunchSafetyStore.archiveAndReset(fileURL: journal, checkpoint: { _ in
            try newer.write(to: self.journal, options: .atomic)
        }))
        XCTAssertEqual(try Data(contentsOf: journal), newer)
    }

    func testOversizedCorruptJournalCanBeArchivedWithoutParsing() throws {
        let original = Data(repeating: 65, count: 65537)
        try original.write(to: journal)
        XCTAssertThrowsError(try LaunchSafetyStore(fileURL: journal))
        let reset = try LaunchSafetyStore.archiveAndReset(fileURL: journal)
        let archive = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasSuffix(".previous.json") })
        XCTAssertEqual(try Data(contentsOf: archive), original)
        XCTAssertTrue(reset.record.needsRecovery)
    }

    func testReadbackExceptionAfterWriteLeavesInterruptedSessionForReopen() throws {
        var bytes: Data?
        var refuseRead = false
        let store = try LaunchSafetyStore(read: {
            if refuseRead { throw CocoaError(.fileReadUnknown) }
            return bytes
        }, write: { data in
            bytes = data
            refuseRead = true
        })
        XCTAssertThrowsError(try store.beginSession())
        XCTAssertEqual(store.record.phase, .idle)
        XCTAssertNil(store.record.sessionID)
        // The write may already have reached storage. A new process must see
        // the unresolved marker, not assume a clean start.
        refuseRead = false
        let reopened = try LaunchSafetyStore(read: { bytes }, write: { bytes = $0 })
        XCTAssertEqual(reopened.record.phase, .starting)
        XCTAssertTrue(reopened.record.needsRecovery)
        XCTAssertNotNil(reopened.record.sessionID)
    }
}
