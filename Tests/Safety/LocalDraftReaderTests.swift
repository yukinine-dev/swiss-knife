import XCTest
@testable import AppSafetyCore

final class LocalDraftReaderTests: XCTestCase {
    private struct Draft: Codable, Equatable {
        let images: [UUID]
    }

    private var root: URL!
    private var project: URL { root.appendingPathComponent("project.json") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func image(_ id: UUID) -> URL {
        root.appendingPathComponent("\(id.uuidString).image")
    }

    private func load(_ reader: inout LocalDraftReader, allowMissing: Bool = true,
                      decodeAsset: (UUID, Data) throws -> Data = { _, data in data }) throws -> (Draft, [UUID: Data])? {
        try reader.load(
            root: root, allowMissingProject: allowMissing,
            decodeDocument: { try JSONDecoder().decode(Draft.self, from: $0) },
            assetIDs: { $0.images },
            decodeAsset: decodeAsset
        )
    }

    private func sparseFile(_ url: URL, size: Int) throws {
        try Data().write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(size))
    }

    func testFreshDraftCanEnableAutosaveButMissingExpectedDraftCannot() throws {
        var reader = LocalDraftReader()
        XCTAssertFalse(reader.loadVerified)
        XCTAssertNil(try load(&reader))
        XCTAssertTrue(reader.loadVerified)
        XCTAssertThrowsError(try load(&reader, allowMissing: false))
        XCTAssertFalse(reader.loadVerified)
        XCTAssertFalse(FileManager.default.fileExists(atPath: project.path))
    }

    func testValidDraftLoadsEachUniqueAssetOnce() throws {
        let first = UUID(), second = UUID()
        let draft = Draft(images: [first, second, first])
        let encoded = try JSONEncoder().encode(draft)
        try encoded.write(to: project)
        try Data([1]).write(to: image(first))
        try Data([2]).write(to: image(second))
        var reader = LocalDraftReader()
        var count = 0
        let result = try XCTUnwrap(load(&reader, decodeAsset: { _, data in
            count += 1
            return data
        }))
        XCTAssertEqual(count, 2)
        XCTAssertEqual(result.0, draft)
        XCTAssertEqual(result.1, [first: Data([1]), second: Data([2])])
        XCTAssertTrue(reader.loadVerified)
        XCTAssertEqual(reader.verifiedProjectBytes, encoded)
    }

    func testCorruptProjectClosesGateAndPreservesOriginal() throws {
        var reader = LocalDraftReader()
        try JSONEncoder().encode(Draft(images: [])).write(to: project)
        XCTAssertNotNil(try load(&reader))
        XCTAssertTrue(reader.loadVerified)
        let broken = Data("invalid json".utf8)
        try broken.write(to: project)
        XCTAssertThrowsError(try load(&reader))
        XCTAssertFalse(reader.loadVerified)
        XCTAssertNil(reader.verifiedProjectBytes)
        XCTAssertEqual(try Data(contentsOf: project), broken)
    }

    func testMissingAssetNeverReturnsPartialDraft() throws {
        let first = UUID(), second = UUID()
        let bytes = try JSONEncoder().encode(Draft(images: [first, second]))
        try bytes.write(to: project)
        try Data([1]).write(to: image(first))
        var reader = LocalDraftReader()
        XCTAssertThrowsError(try load(&reader))
        XCTAssertFalse(reader.loadVerified)
        XCTAssertEqual(try Data(contentsOf: project), bytes)
        XCTAssertEqual(try Data(contentsOf: image(first)), Data([1]))
    }

    func testCorruptAssetDecoderNeverEnablesAutosave() throws {
        let first = UUID()
        try JSONEncoder().encode(Draft(images: [first])).write(to: project)
        try Data([1, 2]).write(to: image(first))
        var reader = LocalDraftReader()
        XCTAssertThrowsError(try load(&reader, decodeAsset: { _, _ in
            throw FileSafetyError.invalidFile
        }))
        XCTAssertFalse(reader.loadVerified)
        XCTAssertEqual(try Data(contentsOf: image(first)), Data([1, 2]))
    }

    func testOversizedProjectFailsBeforeDecoderRuns() throws {
        try sparseFile(project, size: LocalDraftReader.projectLimit + 1)
        var reader = LocalDraftReader()
        var decoded = false
        XCTAssertThrowsError(try reader.load(
            root: root, allowMissingProject: true,
            decodeDocument: { _ in decoded = true; return Draft(images: []) },
            assetIDs: { $0.images }, decodeAsset: { _, data in data }
        ))
        XCTAssertFalse(decoded)
        XCTAssertFalse(reader.loadVerified)
    }

    func testOversizedAssetFailsBeforeDecoderRuns() throws {
        let first = UUID()
        try JSONEncoder().encode(Draft(images: [first])).write(to: project)
        try sparseFile(image(first), size: LocalDraftReader.imageLimit + 1)
        var reader = LocalDraftReader()
        var decoded = false
        XCTAssertThrowsError(try load(&reader, decodeAsset: { _, data in
            decoded = true
            return data
        }))
        XCTAssertFalse(decoded)
        XCTAssertFalse(reader.loadVerified)
    }

    func testSymlinkToMissingOrOtherProjectIsNotFreshDraft() throws {
        let missing = root.appendingPathComponent("missing.json")
        try FileManager.default.createSymbolicLink(at: project, withDestinationURL: missing)
        var reader = LocalDraftReader()
        XCTAssertThrowsError(try load(&reader))
        XCTAssertFalse(reader.loadVerified)
        try JSONEncoder().encode(Draft(images: [])).write(to: missing)
        XCTAssertThrowsError(try load(&reader))
        XCTAssertFalse(reader.loadVerified)
    }

    func testSymlinkAssetIsRejectedWithoutTouchingTarget() throws {
        let first = UUID()
        try JSONEncoder().encode(Draft(images: [first])).write(to: project)
        let other = root.appendingPathComponent("other.image")
        try Data([7]).write(to: other)
        try FileManager.default.createSymbolicLink(at: image(first), withDestinationURL: other)
        var reader = LocalDraftReader()
        XCTAssertThrowsError(try load(&reader))
        XCTAssertFalse(reader.loadVerified)
        XCTAssertEqual(try Data(contentsOf: other), Data([7]))
    }

    func testProjectChangedDuringAssetLoadingIsNotPublished() throws {
        let first = UUID()
        try JSONEncoder().encode(Draft(images: [first])).write(to: project)
        try Data([1]).write(to: image(first))
        let newer = try JSONEncoder().encode(Draft(images: []))
        var reader = LocalDraftReader()
        XCTAssertThrowsError(try load(&reader, decodeAsset: { _, data in
            try newer.write(to: self.project, options: .atomic)
            return data
        }))
        XCTAssertFalse(reader.loadVerified)
        XCTAssertNil(reader.verifiedProjectBytes)
        XCTAssertEqual(try Data(contentsOf: project), newer)
    }

    func testTooManyAssetReferencesFailBeforeDecodingAnyAsset() throws {
        try JSONEncoder().encode(Draft(images: [UUID(), UUID(), UUID()])).write(to: project)
        var reader = LocalDraftReader()
        var decoded = false
        XCTAssertThrowsError(try load(&reader, decodeAsset: { _, data in
            decoded = true
            return data
        }))
        XCTAssertFalse(decoded)
        XCTAssertFalse(reader.loadVerified)
    }
}
