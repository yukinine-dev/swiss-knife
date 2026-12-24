import XCTest
@testable import AppSafetyCore

final class LocalFileTransactionsTests: XCTestCase {
    private var root: URL!
    private let before = Data("{\"version\":1}".utf8)
    private let after = Data("{\"version\":2}".utf8)
    private var file: URL { root.appendingPathComponent("project.json") }
    private func store(checkpoint: @escaping (String) throws -> Void = { _ in }) -> LocalFileTransactions {
        LocalFileTransactions(root: root, allowed: ["project.json"], checkpoint: checkpoint)
    }
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try before.write(to: file)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    func testVerifiedWriteAndRestoreAfterReopeningStore() throws {
        let record = try store().replace("project.json", with: after)
        XCTAssertEqual(record.state, .committed)
        XCTAssertEqual(try Data(contentsOf: file), after)
        try store().restore(record.id)
        XCTAssertEqual(try Data(contentsOf: file), before)
        XCTAssertEqual(try store().records().last?.state, .reverted)
        try store().restore(record.id)
        XCTAssertEqual(try Data(contentsOf: file), before)
    }

    func testInterruptedWriteAtEveryCheckpointIsRecoverable() throws {
        for phase in ["prepared", "writing", "replaced"] {
            let interrupted = store { reached in
                if reached == phase { throw CocoaError(.userCancelled) }
            }
            XCTAssertThrowsError(try interrupted.replace("project.json", with: after))
            let record = try XCTUnwrap(store().records().last)
            XCTAssertTrue(record.state.unfinished)
            XCTAssertThrowsError(try store().replace("project.json", with: Data([3])))
            try store().restore(record.id)
            XCTAssertEqual(try Data(contentsOf: file), before)
        }
    }

    func testInterruptedRestoreIsIdempotent() throws {
        for phase in ["reverting", "restored"] {
            let record = try store().replace("project.json", with: after)
            XCTAssertThrowsError(try store(checkpoint: { if $0 == phase { throw CocoaError(.userCancelled) } }).restore(record.id))
            XCTAssertEqual(try store().records().last?.state, .reverting)
            try store().restore(record.id)
            XCTAssertEqual(try Data(contentsOf: file), before)
        }
    }

    func testForeignEditIsNotOverwrittenByRestore() throws {
        let record = try store().replace("project.json", with: after)
        let foreign = Data("another writer".utf8)
        try foreign.write(to: file)
        XCTAssertThrowsError(try store().restore(record.id))
        XCTAssertEqual(try Data(contentsOf: file), foreign)
    }

    func testCorruptBackupIsRejectedBeforeTouchingTarget() throws {
        let record = try store().replace("project.json", with: after)
        let backup = root.appendingPathComponent(".operations/\(record.id.uuidString)/original.bin")
        try Data([0]).write(to: backup)
        XCTAssertThrowsError(try store().restore(record.id))
        XCTAssertEqual(try Data(contentsOf: file), after)
    }

    func testFailedPreflightLeavesOriginalAndNoOperation() throws {
        let full = LocalFileTransactions(root: root, allowed: ["project.json"], capacity: { _, _ in
            throw FileSafetyError.insufficientSpace
        })
        XCTAssertThrowsError(try full.replace("project.json", with: after))
        XCTAssertEqual(try Data(contentsOf: file), before)
        XCTAssertTrue(try store().records().isEmpty)
    }

    func testExternalChangeAfterSnapshotStopsWrite() throws {
        let foreign = Data("external".utf8)
        let interrupted = store { phase in if phase == "prepared" { try foreign.write(to: self.file) } }
        XCTAssertThrowsError(try interrupted.replace("project.json", with: after))
        XCTAssertEqual(try Data(contentsOf: file), foreign)
        XCTAssertEqual(try store().records().last?.state, .prepared)
    }

    func testRestoringNewFileRemovesOnlyMatchingCreatedContents() throws {
        try FileManager.default.removeItem(at: file)
        let record = try store().replace("project.json", with: after)
        try store().restore(record.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testAllowlistAndSymlinkRestrictions() throws {
        XCTAssertThrowsError(try store().replace("../project.json", with: after))
        XCTAssertThrowsError(try store().replace("other.json", with: after))
        let target = root.appendingPathComponent("original.json")
        try FileManager.default.moveItem(at: file, to: target)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        XCTAssertThrowsError(try store().replace("project.json", with: after))
        XCTAssertEqual(try Data(contentsOf: target), before)
    }

    func testRetentionNeverPrunesUnfinishedOperations() throws {
        _ = try store().replace("project.json", with: after)
        _ = try store().replace("project.json", with: before)
        XCTAssertThrowsError(try store(checkpoint: { if $0 == "prepared" { throw CocoaError(.userCancelled) } })
            .replace("project.json", with: after))
        XCTAssertThrowsError(try store().pruneCompleted(keeping: 1))
        XCTAssertEqual(try store().records().count, 3)
        let pending = try XCTUnwrap(store().records().last)
        try store().restore(pending.id)
        try store().pruneCompleted(keeping: 1)
        XCTAssertEqual(try store().records().count, 1)
    }

    func testArchiveResetPreservesDamagedJournalAndDraftBeforeFreshStart() throws {
        _ = try store().replace("project.json", with: after)
        let record = try XCTUnwrap(store().records().last)
        let metadata = root.appendingPathComponent(".operations/\(record.id.uuidString)/record.json")
        try Data("broken".utf8).write(to: metadata)
        let parent = root.deletingLastPathComponent()
        let export = parent.appendingPathComponent("\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: export) }
        // Place the test root in an isolated parent so archived drafts remain test-owned.
        let isolated = root.appendingPathComponent("isolated")
        let nested = isolated.appendingPathComponent("Draft")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("broken".utf8).write(to: nested.appendingPathComponent("record.json"))
        try DraftRecoveryArchive.archiveAndReset(root: nested, export: export)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: nested.path).isEmpty)
        let files = try SafeArchive.readFiles(export, include: { _ in true })
        XCTAssertEqual(files["record.json"], Data("broken".utf8))
        let retained = try FileManager.default.contentsOfDirectory(at: isolated.appendingPathComponent("ArchivedDrafts"), includingPropertiesForKeys: nil)
        XCTAssertEqual(retained.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(retained.first).appendingPathComponent("record.json")), Data("broken".utf8))
    }

    func testExternalChangeAfterPersistingIntentStopsWrite() throws {
        let foreign = Data("edit during intent".utf8)
        let interrupted = store { phase in if phase == "writing" { try foreign.write(to: self.file) } }
        XCTAssertThrowsError(try interrupted.replace("project.json", with: after))
        XCTAssertEqual(try Data(contentsOf: file), foreign)
        XCTAssertEqual(try store().records().last?.state, .writing)
    }

    func testLostOriginalHashCannotAuthorizeDeletingExistingDraft() throws {
        let record = try store().replace("project.json", with: after)
        let metadata = root.appendingPathComponent(".operations/\(record.id.uuidString)/record.json")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: metadata)) as? [String: Any])
        json.removeValue(forKey: "originalHash")
        try JSONSerialization.data(withJSONObject: json).write(to: metadata)
        XCTAssertThrowsError(try store().restore(record.id))
        XCTAssertEqual(try Data(contentsOf: file), after)
    }

    func testLegacyAbsentOriginalIsNotAuthorityToDeleteDraft() throws {
        try FileManager.default.removeItem(at: file)
        let record = try store().replace("project.json", with: after)
        let metadata = root.appendingPathComponent(".operations/\(record.id.uuidString)/record.json")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: metadata)) as? [String: Any])
        json["schema"] = 1
        json.removeValue(forKey: "originalExisted")
        try JSONSerialization.data(withJSONObject: json).write(to: metadata)
        XCTAssertThrowsError(try store().restore(record.id))
        XCTAssertEqual(try Data(contentsOf: file), after)
    }

    func testDamagedPriorSnapshotBlocksNewWriteAndPruning() throws {
        let first = try store().replace("project.json", with: after)
        _ = try store().replace("project.json", with: before)
        let original = root.appendingPathComponent(".operations/\(first.id.uuidString)/original.bin")
        try FileManager.default.removeItem(at: original)
        XCTAssertThrowsError(try store().replace("project.json", with: Data([3])))
        XCTAssertThrowsError(try store().pruneCompleted(keeping: 1))
        XCTAssertEqual(try store().records().count, 2)
        XCTAssertEqual(try Data(contentsOf: file), before)
    }

    func testLegacyRecordWithVerifiedOriginalCanStillBeRestored() throws {
        let record = try store().replace("project.json", with: after)
        let metadata = root.appendingPathComponent(".operations/\(record.id.uuidString)/record.json")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: metadata)) as? [String: Any])
        json["schema"] = 1
        json.removeValue(forKey: "originalExisted")
        try JSONSerialization.data(withJSONObject: json).write(to: metadata)
        try store().restore(record.id)
        XCTAssertEqual(try Data(contentsOf: file), before)
    }

    func testOlderRestoreCannotInterfereWithAnotherUnfinishedOperation() throws {
        let first = try store().replace("project.json", with: after)
        let interrupted = store { phase in
            if phase == "prepared" { throw CocoaError(.userCancelled) }
        }
        XCTAssertThrowsError(try interrupted.replace("project.json", with: Data([3])))
        let pending = try XCTUnwrap(store().records().last)
        XCTAssertEqual(pending.state, .prepared)
        XCTAssertThrowsError(try store().restore(first.id))
        XCTAssertEqual(try Data(contentsOf: file), after)
        XCTAssertEqual(try store().records().last?.state, .prepared)
        try store().restore(pending.id)
        try store().restore(first.id)
        XCTAssertEqual(try Data(contentsOf: file), before)
    }

    func testOlderCreationCannotDeleteNewerMatchingDraft() throws {
        try FileManager.default.removeItem(at: file)
        let first = try store().replace("project.json", with: after)
        let second = try store().replace("project.json", with: before)
        let third = try store().replace("project.json", with: after)
        XCTAssertThrowsError(try store().restore(first.id))
        XCTAssertEqual(try Data(contentsOf: file), after)
        XCTAssertEqual(try store().records().filter { $0.state == .committed }.count, 3)
        // Explicitly resolving the later versions makes the original creation
        // eligible for ordinary rollback again.
        try store().restore(third.id)
        try store().restore(second.id)
        try store().restore(first.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testUncertainJournalDirectorySyncPreventsTargetReplacement() throws {
        let failing = LocalFileTransactions(root: root, allowed: ["project.json"], directorySync: { url in
            if url.lastPathComponent == ".operations" { throw CocoaError(.fileWriteUnknown) }
            try LocalFileTransactions.synchronizeDirectory(url)
        })
        XCTAssertThrowsError(try failing.replace("project.json", with: after))
        XCTAssertEqual(try Data(contentsOf: file), before)
        let record = try XCTUnwrap(store().records().last)
        XCTAssertEqual(record.state, .prepared)
        try store().restore(record.id)
        XCTAssertEqual(try Data(contentsOf: file), before)
    }

    func testUncertainTargetDirectorySyncLeavesRecoverableWritingIntent() throws {
        var rootSyncs = 0
        let failing = LocalFileTransactions(root: root, allowed: ["project.json"], directorySync: { url in
            if url.standardizedFileURL.path == self.root.standardizedFileURL.path {
                rootSyncs += 1
                if rootSyncs == 2 { throw CocoaError(.fileWriteUnknown) }
            }
            try LocalFileTransactions.synchronizeDirectory(url)
        })
        XCTAssertThrowsError(try failing.replace("project.json", with: after))
        XCTAssertEqual(try Data(contentsOf: file), after)
        let record = try XCTUnwrap(store().records().last)
        XCTAssertEqual(record.state, .writing)
        try store().restore(record.id)
        XCTAssertEqual(try Data(contentsOf: file), before)
    }

    func testUncertainDeletionDirectorySyncLeavesRecoverableRevertingIntent() throws {
        try FileManager.default.removeItem(at: file)
        let record = try store().replace("project.json", with: after)
        let failing = LocalFileTransactions(root: root, allowed: ["project.json"], directorySync: { url in
            if url.standardizedFileURL.path == self.root.standardizedFileURL.path {
                throw CocoaError(.fileWriteUnknown)
            }
            try LocalFileTransactions.synchronizeDirectory(url)
        })
        XCTAssertThrowsError(try failing.restore(record.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(try store().records().last?.state, .reverting)
        try store().restore(record.id)
        XCTAssertEqual(try store().records().last?.state, .reverted)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testNonCanonicalRecordDirectoryIsRejectedWithoutChangingDraft() throws {
        let record = try store().replace("project.json", with: after)
        let operations = root.appendingPathComponent(".operations")
        let canonical = operations.appendingPathComponent(record.id.uuidString)
        let temporary = operations.appendingPathComponent("temporary")
        let alias = operations.appendingPathComponent(record.id.uuidString.lowercased())
        guard canonical.lastPathComponent != alias.lastPathComponent else {
            throw XCTSkip("UUID spelling contains no letters")
        }
        // Rename through an intermediate name for a case-insensitive filesystem.
        try FileManager.default.moveItem(at: canonical, to: temporary)
        try FileManager.default.moveItem(at: temporary, to: alias)
        XCTAssertThrowsError(try store().records())
        XCTAssertThrowsError(try store().restore(record.id))
        XCTAssertEqual(try Data(contentsOf: file), after)
    }

    func testInsufficientSpaceBeforeRestorePreservesCommittedDraftAndRecord() throws {
        let written = try store().replace("project.json", with: after)
        let full = LocalFileTransactions(root: root, allowed: ["project.json"], capacity: { _, _ in
            throw FileSafetyError.insufficientSpace
        })
        XCTAssertThrowsError(try full.restore(written.id))
        XCTAssertEqual(try Data(contentsOf: file), after)
        XCTAssertEqual(try store().records().last?.state, .committed)
        try store().restore(written.id)
        XCTAssertEqual(try Data(contentsOf: file), before)
    }

    func testCancelledCreationRollbackRemainsRecoverableAfterReopen() throws {
        try FileManager.default.removeItem(at: file)
        let record = try store().replace("project.json", with: after)
        XCTAssertThrowsError(try store(checkpoint: { phase in
            if phase == "restored" { throw CocoaError(.userCancelled) }
        }).restore(record.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(try store().records().last?.state, .reverting)
        try store().restore(record.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(try store().records().last?.state, .reverted)
    }

    func testArchiveResetRefusesExistingExportWithoutTouchingDraft() throws {
        let isolated = root.appendingPathComponent("isolated")
        let nested = isolated.appendingPathComponent("Draft")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let project = nested.appendingPathComponent("project.json")
        let export = isolated.appendingPathComponent("existing.zip")
        let blocker = Data("existing backup must be kept".utf8)
        try before.write(to: project)
        try blocker.write(to: export)
        XCTAssertThrowsError(try DraftRecoveryArchive.archiveAndReset(root: nested, export: export))
        XCTAssertEqual(try Data(contentsOf: project), before)
        XCTAssertEqual(try Data(contentsOf: export), blocker)
        XCTAssertFalse(FileManager.default.fileExists(atPath: isolated.appendingPathComponent("ArchivedDrafts").path))
    }

    func testArchivingFailureAfterVerifiedExportKeepsOriginalAndExport() throws {
        let isolated = root.appendingPathComponent("isolated")
        let nested = isolated.appendingPathComponent("Draft")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let project = nested.appendingPathComponent("project.json")
        let export = isolated.appendingPathComponent("export.zip")
        let blocker = isolated.appendingPathComponent("ArchivedDrafts")
        try before.write(to: project)
        try Data([42]).write(to: blocker)  // cannot create the archive directory
        XCTAssertThrowsError(try DraftRecoveryArchive.archiveAndReset(root: nested, export: export))
        XCTAssertEqual(try Data(contentsOf: project), before)
        XCTAssertEqual(try Data(contentsOf: blocker), Data([42]))
        XCTAssertEqual(try SafeArchive.readFiles(export, include: { _ in true }), ["project.json": before])
        // Only after resolving the blocker can another verified export permit reset.
        try FileManager.default.removeItem(at: blocker)
        let retry = isolated.appendingPathComponent("retry.zip")
        try DraftRecoveryArchive.archiveAndReset(root: nested, export: retry)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: nested.path).isEmpty)
        XCTAssertEqual(try SafeArchive.readFiles(retry, include: { _ in true }), ["project.json": before])
        XCTAssertEqual(try SafeArchive.readFiles(export, include: { _ in true }), ["project.json": before])
    }

    func testTwoEditorsCannotOverwriteNewerSavedDraft() throws {
        let first = store()
        let stale = store()
        let firstOpened = try first.currentRevision("project.json")
        let staleOpened = try stale.currentRevision("project.json")
        XCTAssertEqual(firstOpened, staleOpened)
        let committed = try first.replace("project.json", with: after, matching: firstOpened)
        XCTAssertEqual(committed, try store().currentRevision("project.json"))
        XCTAssertThrowsError(try stale.replace("project.json", with: Data([3]), matching: staleOpened)) {
            XCTAssertTrue($0 is LocalDraftRevisionError)
        }
        XCTAssertEqual(try Data(contentsOf: file), after)
        XCTAssertEqual(try store().records().count, 1)
        let reloaded = try stale.currentRevision("project.json")
        let next = try stale.replace("project.json", with: Data([3]), matching: reloaded)
        XCTAssertEqual(next, try store().currentRevision("project.json"))
        XCTAssertEqual(try Data(contentsOf: file), Data([3]))
    }

    func testTwoFreshEditorsCannotReplaceAnotherCreatedDraft() throws {
        try FileManager.default.removeItem(at: file)
        let first = store(), stale = store()
        let firstOpened = try first.currentRevision("project.json")
        let staleOpened = try stale.currentRevision("project.json")
        XCTAssertNil(firstOpened.projectBytes)
        _ = try first.replace("project.json", with: after, matching: firstOpened)
        XCTAssertThrowsError(try stale.replace("project.json", with: before, matching: staleOpened)) {
            XCTAssertTrue($0 is LocalDraftRevisionError)
        }
        XCTAssertEqual(try Data(contentsOf: file), after)
        XCTAssertEqual(try store().records().count, 1)
    }

    func testIdenticalBytesAfterNewerHistoryDoNotMakeStaleEditorCurrent() throws {
        let staleOpened = try store().currentRevision("project.json")
        let changed = try store().replace("project.json", with: after, matching: staleOpened)
        let returned = try store().replace("project.json", with: before, matching: changed)
        XCTAssertEqual(returned.projectBytes, staleOpened.projectBytes)
        XCTAssertNotEqual(returned, staleOpened)
        XCTAssertThrowsError(try store().replace("project.json", with: Data([3]), matching: staleOpened)) {
            XCTAssertTrue($0 is LocalDraftRevisionError)
        }
        XCTAssertEqual(try Data(contentsOf: file), before)
        XCTAssertEqual(try store().records().count, 2)
    }

    func testExternalLocalEditWithoutJournalStillInvalidatesOpenedRevision() throws {
        let opened = try store().currentRevision("project.json")
        let other = Data("another saved draft".utf8)
        try other.write(to: file, options: .atomic)
        XCTAssertThrowsError(try store().replace("project.json", with: after, matching: opened)) {
            XCTAssertTrue($0 is LocalDraftRevisionError)
        }
        XCTAssertEqual(try Data(contentsOf: file), other)
        XCTAssertTrue(try store().records().isEmpty)
    }

    func testStalePrunePreservesHistoryAndFreshPrunedVersionCanSaveAfterReopen() throws {
        let opened = try store().currentRevision("project.json")
        let first = try store().replace("project.json", with: after, matching: opened)
        let second = try store().replace("project.json", with: before, matching: first)
        XCTAssertThrowsError(try store().pruneCompleted(keeping: 1, matching: first)) {
            XCTAssertTrue($0 is LocalDraftRevisionError)
        }
        XCTAssertEqual(try store().records().count, 2)
        XCTAssertEqual(try Data(contentsOf: file), before)
        let pruned = try store().pruneCompleted(keeping: 1, matching: second)
        let reopened = store()
        XCTAssertEqual(pruned, try reopened.currentRevision("project.json"))
        XCTAssertEqual(try reopened.records().count, 1)
        XCTAssertThrowsError(try reopened.replace("project.json", with: Data([9]), matching: second))
        let newVersion = try reopened.replace("project.json", with: Data([9]), matching: pruned)
        XCTAssertEqual(newVersion, try store().currentRevision("project.json"))
        XCTAssertEqual(try Data(contentsOf: file), Data([9]))
    }

    func testCompositeEditorGateDoesNotBlockInnerLocalTransaction() throws {
        try OperationGate.draftEditor.run {
            XCTAssertThrowsError(try OperationGate.draftEditor.run { 0 })
            let opened = try store().currentRevision("project.json")
            _ = try store().replace("project.json", with: after, matching: opened)
        }
        XCTAssertEqual(try Data(contentsOf: file), after)
        XCTAssertEqual(try OperationGate.draftEditor.run { 1 }, 1)
    }
}
