import XCTest
import ZIPFoundation
@testable import AppSafetyCore

final class SafeArchiveTests: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func archive(_ items: [(String, Data, Entry.EntryType)]) throws -> URL {
        let url = root.appendingPathComponent("\(UUID().uuidString).zip")
        let zip = try Archive(url: url, accessMode: .create)
        for (path, data, type) in items {
            try zip.addEntry(with: path, type: type, uncompressedSize: Int64(data.count), compressionMethod: .none) { position, size in
                data.subdata(in: Int(position)..<(Int(position) + size))
            }
        }
        return url
    }

    func testValidArchiveExtractsCompleteFiles() throws {
        let url = try archive([("folder/", Data(), .directory), ("folder/a.txt", Data("hello".utf8), .file)])
        let destination = root.appendingPathComponent("out")
        try SafeArchive.extract(url, to: destination)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("folder/a.txt")), Data("hello".utf8))
    }

    func testTraversalAbsoluteBackslashAndLinksAreRejected() throws {
        for path in ["../escape", "/absolute", "folder/../escape", "a\\b", "C:drive", "a//b", "a/./b"] {
            let url = try archive([(path, Data([1]), .file)])
            XCTAssertThrowsError(try SafeArchive.validate(url), path)
        }
        let linked = try archive([("link", Data("../outside".utf8), .symlink)])
        XCTAssertThrowsError(try SafeArchive.validate(linked))
    }

    func testPathAliasesAndFileDirectoryConflictsAreRejectedInEitherOrder() throws {
        for pair in [("A.txt", "a.txt"), ("é.txt", "e\u{301}.txt"), ("a", "a/b"), ("a/b", "a")] {
            let url = try archive([(pair.0, Data([1]), .file), (pair.1, Data([2]), .file)])
            XCTAssertThrowsError(try SafeArchive.validate(url))
        }
    }

    func testEntryCountSizeAndTotalBudgets() throws {
        let url = try archive([("a", Data([1, 2]), .file), ("b", Data([3, 4]), .file)])
        var budget = ArchiveBudget()
        budget.count = 1
        XCTAssertThrowsError(try SafeArchive.validate(url, budget: budget))
        budget = ArchiveBudget(); budget.entry = 1
        XCTAssertThrowsError(try SafeArchive.validate(url, budget: budget))
        budget = ArchiveBudget(); budget.expanded = 3
        XCTAssertThrowsError(try SafeArchive.validate(url, budget: budget))
        budget = ArchiveBudget(); budget.compressed = 1
        XCTAssertThrowsError(try SafeArchive.validate(url, budget: budget))
        XCTAssertThrowsError(try SafeArchive.readFiles(url, memoryLimit: 3, include: { _ in true }))
    }

    func testCorruptCRCDoesNotPublishPartialExtraction() throws {
        let payload = Data("UniquePayloadForCRC".utf8)
        let url = try archive([("a", payload, .file)])
        var bytes = try Data(contentsOf: url)
        let range = try XCTUnwrap(bytes.range(of: payload))
        bytes[range.lowerBound] ^= 0xff
        try bytes.write(to: url)
        let destination = root.appendingPathComponent("out")
        XCTAssertThrowsError(try SafeArchive.extract(url, to: destination))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), [])
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path).contains(where: { $0.hasPrefix(".extract-") }))
    }

    func testTruncatedCentralDirectoryCannotSilentlyDropEntries() throws {
        let url = try archive([("a", Data([1]), .file), ("b", Data([2]), .file)])
        var bytes = try Data(contentsOf: url)
        let signature = Data([0x50, 0x4b, 0x01, 0x02])
        let first = try XCTUnwrap(bytes.range(of: signature))
        let second = try XCTUnwrap(bytes.range(of: signature, in: first.upperBound..<bytes.endIndex))
        bytes[second.lowerBound] = 0
        try bytes.write(to: url)
        XCTAssertThrowsError(try SafeArchive.validate(url))
    }

    func testExistingDestinationAndSymlinkAreNotOverwritten() throws {
        let url = try archive([("a", Data([1]), .file)])
        let destination = root.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let existing = destination.appendingPathComponent("keep")
        try Data([42]).write(to: existing)
        XCTAssertThrowsError(try SafeArchive.extract(url, to: destination))
        XCTAssertEqual(try Data(contentsOf: existing), Data([42]))
        let link = root.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: destination)
        XCTAssertThrowsError(try SafeArchive.extract(url, to: link))
    }

    func testRecoveryExportIncludesHiddenJournalAndRoundTrips() throws {
        let source = root.appendingPathComponent("draft")
        try FileManager.default.createDirectory(at: source.appendingPathComponent(".operations"), withIntermediateDirectories: true)
        try Data("manifest".utf8).write(to: source.appendingPathComponent("project.json"))
        try Data("backup".utf8).write(to: source.appendingPathComponent(".operations/original.bin"))
        let output = root.appendingPathComponent("backup.zip")
        try SafeArchive.exportDirectory(source, to: output)
        let files = try SafeArchive.readFiles(output, include: { _ in true })
        XCTAssertEqual(files["project.json"], Data("manifest".utf8))
        XCTAssertEqual(files[".operations/original.bin"], Data("backup".utf8))
        XCTAssertThrowsError(try SafeArchive.exportDirectory(source, to: output))
        XCTAssertThrowsError(try SafeArchive.exportDirectory(source, to: source.appendingPathComponent("nested.zip")))
    }

    func testProtectedOperationsRejectReentrancy() throws {
        try OperationGate.shared.run {
            XCTAssertThrowsError(try OperationGate.shared.run { 1 })
        }
        XCTAssertEqual(try OperationGate.shared.run { 2 }, 2)
    }

    func testMacMetadataIsIgnoredOnlyAfterPathValidation() throws {
        let url = try archive([("__MACOSX/._0.png", Data([0]), .file), ("0.png", Data([1]), .file)])
        XCTAssertEqual(try SafeArchive.readFiles(url, include: { _ in true }), ["0.png": Data([1])])
        let bad = try archive([("__MACOSX/../outside", Data([0]), .file)])
        XCTAssertThrowsError(try SafeArchive.validate(bad))
    }

    func testImplicitDirectoryAliasesAreRejectedInBothOrders() throws {
        for pair in [("Folder/a.txt", "folder/b.txt"), ("é/a.txt", "e\u{301}/b.txt")] {
            for ordered in [pair, (pair.1, pair.0)] {
                var index = ArchivePathIndex()
                _ = try index.insert(ordered.0, directory: false)
                XCTAssertThrowsError(try index.insert(ordered.1, directory: false))
            }
        }
        for pair in [("Folder/a.txt", "folder/b.txt"), ("folder/a.txt", "Folder/b.txt")] {
            let url = try archive([(pair.0, Data([1]), .file), (pair.1, Data([2]), .file)])
            let destination = root.appendingPathComponent(UUID().uuidString)
            XCTAssertThrowsError(try SafeArchive.extract(url, to: destination))
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        }
    }

    func testExplicitAndImplicitDirectorySpellingsMustMatch() throws {
        var index = ArchivePathIndex()
        XCTAssertEqual(try index.insert("Folder/a.txt", directory: false), "Folder/a.txt")
        XCTAssertThrowsError(try index.insert("folder/", directory: true))

        var explicit = ArchivePathIndex()
        XCTAssertEqual(try explicit.insert("Folder/", directory: true), "Folder")
        XCTAssertThrowsError(try explicit.insert("folder/a.txt", directory: false))

        let url = try archive([("Folder/a.txt", Data([1]), .file),
                               ("Folder/", Data(), .directory),
                               ("Folder/b.txt", Data([2]), .file)])
        let destination = root.appendingPathComponent("shared")
        try SafeArchive.extract(url, to: destination)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("Folder/a.txt")), Data([1]))
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("Folder/b.txt")), Data([2]))
    }
    func testRecoveryExportRefusesSameLengthSourceMutation() throws {
        let source = root.appendingPathComponent("draft")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let file = source.appendingPathComponent("project.json")
        try Data([1, 2, 3]).write(to: file)
        let output = root.appendingPathComponent("backup.zip")
        var didFinish = false
        XCTAssertThrowsError(try SafeArchive.exportDirectory(source, to: output, checkpoint: {
            try Data([4, 5, 6]).write(to: file)
        }, afterVerifiedExport: { didFinish = true }))
        XCTAssertFalse(didFinish)
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        XCTAssertEqual(try Data(contentsOf: file), Data([4, 5, 6]))
    }

    func testRecoveryExportRefusesNewFileAddedDuringCopy() throws {
        let source = root.appendingPathComponent("draft")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data([1]).write(to: source.appendingPathComponent("project.json"))
        let extra = source.appendingPathComponent("new.bin")
        let output = root.appendingPathComponent("backup.zip")
        XCTAssertThrowsError(try SafeArchive.exportDirectory(source, to: output, checkpoint: {
            try Data([2]).write(to: extra)
        }, afterVerifiedExport: {}))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        XCTAssertEqual(try Data(contentsOf: extra), Data([2]))
    }

    func testRecoveryExportCallbackHoldsLockAndSeesVerifiedArchive() throws {
        let source = root.appendingPathComponent("draft")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data([1]).write(to: source.appendingPathComponent("project.json"))
        let output = root.appendingPathComponent("backup.zip")
        var didFinish = false
        try SafeArchive.exportDirectory(source, to: output, afterVerifiedExport: {
            XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
            XCTAssertThrowsError(try OperationGate.shared.run { 1 })
            didFinish = true
        })
        XCTAssertTrue(didFinish)
        XCTAssertEqual(try SafeArchive.readFiles(output, include: { _ in true }), ["project.json": Data([1])])
    }

    func testRecoveryExportRejectsAliasedFoldersWhereFilesystemPermitsThem() throws {
        let source = root.appendingPathComponent("draft")
        let first = source.appendingPathComponent("Folder")
        let second = source.appendingPathComponent("folder")
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: second.path) {
            throw XCTSkip("Filesystem folds folder names; two distinct folders cannot be created.")
        }
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        try Data([1]).write(to: first.appendingPathComponent("a"))
        try Data([2]).write(to: second.appendingPathComponent("b"))
        let output = root.appendingPathComponent("backup.zip")
        XCTAssertThrowsError(try SafeArchive.exportDirectory(source, to: output))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }
    func testRecoveryExportDoesNotFollowDanglingDestinationSymbolicLink() throws {
        let source = root.appendingPathComponent("draft")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data([1]).write(to: source.appendingPathComponent("project.json"))
        let missing = root.appendingPathComponent("unrelated.zip")
        let output = root.appendingPathComponent("backup.zip")
        try FileManager.default.createSymbolicLink(at: output, withDestinationURL: missing)
        XCTAssertThrowsError(try SafeArchive.exportDirectory(source, to: output))
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: output.path)[.type] as? FileAttributeType, .typeSymbolicLink)
    }

    func testRecoveryExportUnderAliasedAncestorUsesRelativePaths() throws {
        let realParent = root.appendingPathComponent("real")
        let realDraft = realParent.appendingPathComponent("draft")
        try FileManager.default.createDirectory(at: realDraft.appendingPathComponent("nested"), withIntermediateDirectories: true)
        let bytes = Data("backup bytes".utf8)
        try bytes.write(to: realDraft.appendingPathComponent("nested/file"))
        let alias = root.appendingPathComponent("parentAlias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: realParent)
        let viaAlias = alias.appendingPathComponent("draft")
        let output = root.appendingPathComponent("aliased-parent.zip")
        try SafeArchive.exportDirectory(viaAlias, to: output)
        XCTAssertEqual(try SafeArchive.readFiles(output, include: { _ in true }), ["nested/file": bytes])
        XCTAssertEqual(try Data(contentsOf: realDraft.appendingPathComponent("nested/file")), bytes)
    }

    func testLowMemoryBudgetLeavesArchiveIntactAndCanRetry() throws {
        let url = try archive([("first", Data([1, 2]), .file), ("second", Data([3, 4]), .file)])
        let original = try Data(contentsOf: url)
        // Simulate only three bytes of budget rather than exhausting actual RAM.
        XCTAssertThrowsError(try SafeArchive.readFiles(url, memoryLimit: 3, include: { _ in true }))
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertEqual(try SafeArchive.readFiles(url, memoryLimit: 2, include: { $0 == "first" }),
                       ["first": Data([1, 2])])
        XCTAssertEqual(try SafeArchive.readFiles(url, memoryLimit: 4, include: { _ in true }),
                       ["first": Data([1, 2]), "second": Data([3, 4])])
    }

    func testCancelledExportNeverPublishesOrRunsResetCallback() throws {
        let draft = root.appendingPathComponent("draft")
        try FileManager.default.createDirectory(at: draft, withIntermediateDirectories: true)
        let project = draft.appendingPathComponent("project.json")
        let bytes = Data("synthetic draft".utf8)
        try bytes.write(to: project)
        let export = root.appendingPathComponent("export.zip")
        var resetCalled = false
        XCTAssertThrowsError(try SafeArchive.exportDirectory(draft, to: export,
            checkpoint: { throw CocoaError(.userCancelled) },
            afterVerifiedExport: { resetCalled = true }
        ))
        XCTAssertFalse(resetCalled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: export.path))
        XCTAssertEqual(try Data(contentsOf: project), bytes)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path)
            .contains(where: { $0.hasPrefix(".backup-") }))
        try SafeArchive.exportDirectory(draft, to: export)
        XCTAssertEqual(try SafeArchive.readFiles(export, include: { _ in true }), ["project.json": bytes])
    }
}
