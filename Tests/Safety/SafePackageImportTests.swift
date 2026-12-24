import XCTest
@testable import AppSafetyCore

final class SafePackageImportTests: XCTestCase {
    private var directory: URL!
    private var documents: URL { directory.appendingPathComponent("Documents") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    func testRepeatedImportKeepsOriginalAndBothCopies() throws {
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let source = documents.appendingPathComponent("theme.passthm")
        let data = Data(repeating: 42, count: 2 * 1024 * 1024 + 19)
        try data.write(to: source)
        let first = try SafePackageImport.copy(from: source, to: documents)
        let second = try SafePackageImport.copy(from: source, to: documents)
        XCTAssertNotEqual(first, second)
        XCTAssertNotEqual(first, source)
        XCTAssertEqual(try Data(contentsOf: source), data)
        XCTAssertEqual(try Data(contentsOf: first), data)
        XCTAssertEqual(try Data(contentsOf: second), data)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: documents.path).count, 3)
    }

    func testEmptyFileAndDirectoryCannotBeImported() throws {
        let source = directory.appendingPathComponent("empty.tendies")
        try Data().write(to: source)
        XCTAssertThrowsError(try SafePackageImport.copy(from: source, to: documents))
        let folder = directory.appendingPathComponent("folder.passthm")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertThrowsError(try SafePackageImport.copy(from: folder, to: documents))
        XCTAssertFalse(FileManager.default.fileExists(atPath: documents.path))
    }

    func testUnsupportedURLAndExtensionAreRejected() throws {
        XCTAssertThrowsError(try SafePackageImport.copy(
            from: XCTUnwrap(URL(string: "https://example.com/theme.passthm")), to: documents))
        let source = directory.appendingPathComponent("theme.zip")
        try Data([1]).write(to: source)
        XCTAssertThrowsError(try SafePackageImport.copy(from: source, to: documents))
    }

    func testOversizedPackageIsRejectedBeforeCopy() throws {
        let source = directory.appendingPathComponent("huge.tendies")
        XCTAssertTrue(FileManager.default.createFile(atPath: source.path, contents: nil))
        let file = try FileHandle(forWritingTo: source)
        try file.truncate(atOffset: UInt64(SafePackageImport.maximumBytes + 1))
        try file.close()
        XCTAssertThrowsError(try SafePackageImport.copy(from: source, to: documents))
        XCTAssertFalse(FileManager.default.fileExists(atPath: documents.path))
    }

    func testSymlinkPackageIsRejected() throws {
        let original = directory.appendingPathComponent("original")
        try Data([1, 2, 3]).write(to: original)
        let source = directory.appendingPathComponent("linked.passthm")
        try FileManager.default.createSymbolicLink(at: source, withDestinationURL: original)
        XCTAssertThrowsError(try SafePackageImport.copy(from: source, to: documents))
        XCTAssertEqual(try Data(contentsOf: original), Data([1, 2, 3]))
    }

    func testDestinationFailureDoesNotDeleteExistingData() throws {
        let source = directory.appendingPathComponent("theme.tendies")
        try Data([1]).write(to: source)
        let existing = Data("keep me".utf8)
        try existing.write(to: documents)
        XCTAssertThrowsError(try SafePackageImport.copy(from: source, to: documents))
        XCTAssertEqual(try Data(contentsOf: documents), existing)
        XCTAssertEqual(try Data(contentsOf: source), Data([1]))
    }

    func testDestinationSymlinkIsRejected() throws {
        let real = directory.appendingPathComponent("real")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: documents, withDestinationURL: real)
        let source = directory.appendingPathComponent("theme.passthm")
        try Data([1]).write(to: source)
        XCTAssertThrowsError(try SafePackageImport.copy(from: source, to: documents))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: real.path).isEmpty)
    }

    func testSameLengthSourceReplacementDoesNotPublishPackage() throws {
        let source = directory.appendingPathComponent("theme.passthm")
        let original = Data([1, 2, 3])
        let replacement = Data([4, 5, 6])
        try original.write(to: source)
        XCTAssertThrowsError(try SafePackageImport.copy(from: source, to: documents) { _ in
            try replacement.write(to: source, options: .atomic)
        })
        XCTAssertEqual(try Data(contentsOf: source), replacement)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: documents.path), [])
    }

    func testSameLengthStagingCorruptionDoesNotPublishPackage() throws {
        let source = directory.appendingPathComponent("theme.tendies")
        let original = Data([1, 2, 3])
        try original.write(to: source)
        XCTAssertThrowsError(try SafePackageImport.copy(from: source, to: documents) { staging in
            let file = try FileHandle(forWritingTo: staging)
            defer { try? file.close() }
            try file.write(contentsOf: Data([99]))
            try file.synchronize()
        })
        XCTAssertEqual(try Data(contentsOf: source), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: documents.path), [])
    }

    func testInjectedCopyInterruptionKeepsEarlierPackage() throws {
        let source = directory.appendingPathComponent("theme.tendies")
        let original = Data([1, 2, 3])
        try original.write(to: source)
        let earlier = try SafePackageImport.copy(from: source, to: documents)
        XCTAssertThrowsError(try SafePackageImport.copy(from: source, to: documents) { _ in
            throw PackageImportError.incompleteCopy
        })
        XCTAssertEqual(try Data(contentsOf: source), original)
        XCTAssertEqual(try Data(contentsOf: earlier), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: documents.path), [earlier.lastPathComponent])
    }

    func testInjectedInsufficientSpaceKeepsOriginalAndPriorImport() throws {
        let source = directory.appendingPathComponent("synthetic.tendies")
        let bytes = Data([1, 2, 3])
        try bytes.write(to: source)
        let prior = try SafePackageImport.copy(from: source, to: documents)
        var preflightCalled = false
        XCTAssertThrowsError(try SafePackageImport.copy(
            from: source, to: documents,
            capacity: { destination, required in
                preflightCalled = true
                XCTAssertEqual(destination.path, self.documents.path)
                XCTAssertEqual(required, UInt64(bytes.count))
                throw FileSafetyError.insufficientSpace
            },
            checkpoint: { _ in XCTFail("Copy must stop before staging and readback") }
        ))
        XCTAssertTrue(preflightCalled)
        XCTAssertEqual(try Data(contentsOf: source), bytes)
        XCTAssertEqual(try Data(contentsOf: prior), bytes)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: documents.path), [prior.lastPathComponent])
        // A subsequent ordinary import proves failure released the local gate.
        let retry = try SafePackageImport.copy(from: source, to: documents)
        XCTAssertEqual(try Data(contentsOf: retry), bytes)
    }
}
