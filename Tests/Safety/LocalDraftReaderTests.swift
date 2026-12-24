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

    private func encoded(_ ids: [UUID], images: [UUID: Data]) throws -> Data {
        try LocalDraftReader.encode(Draft(images: ids), assetIDs: { $0.images }, images: images)
    }

    private func load(_ reader: inout LocalDraftReader, allowMissing: Bool = true,
                      decodeAsset: (UUID, Data) throws -> Data = { _, data in data }) throws -> (Draft, [UUID: Data])? {
        try reader.load(
            root: root, allowMissingProject: allowMissing,
            documentType: Draft.self, assetIDs: { $0.images },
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
        let encoded = try self.encoded(draft.images, images: [first: Data([1]), second: Data([2])])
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
        try encoded([], images: [:]).write(to: project)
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
        let bytes = try encoded([first, second], images: [first: Data([1]), second: Data([2])])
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
        try encoded([first], images: [first: Data([1, 2])]).write(to: project)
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
            documentType: Draft.self, assetIDs: { $0.images },
            validateDocument: { _ in decoded = true }, decodeAsset: { _, data in data }
        ))
        XCTAssertFalse(decoded)
        XCTAssertFalse(reader.loadVerified)
    }

    func testOversizedAssetFailsBeforeDecoderRuns() throws {
        let first = UUID()
        try encoded([first], images: [first: Data([1])]).write(to: project)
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
        try encoded([], images: [:]).write(to: missing)
        XCTAssertThrowsError(try load(&reader))
        XCTAssertFalse(reader.loadVerified)
    }

    func testSymlinkAssetIsRejectedWithoutTouchingTarget() throws {
        let first = UUID()
        try encoded([first], images: [first: Data([7])]).write(to: project)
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
        try encoded([first], images: [first: Data([1])]).write(to: project)
        try Data([1]).write(to: image(first))
        let newer = try encoded([], images: [:])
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
        let raw: [String: Any] = ["formatVersion": 1, "document": ["images": [UUID(), UUID(), UUID()].map(\.uuidString)], "assets": [[String: Any]]()]
        try JSONSerialization.data(withJSONObject: raw).write(to: project)
        var reader = LocalDraftReader()
        var decoded = false
        XCTAssertThrowsError(try load(&reader, decodeAsset: { _, data in
            decoded = true
            return data
        }))
        XCTAssertFalse(decoded)
        XCTAssertFalse(reader.loadVerified)
    }

    func testSHA256KnownVectorAndJournaledRoundTrip() throws {
        let id = UUID()
        let data = Data("abc".utf8)
        let bytes = try encoded([id], images: [id: data])
        let manifest = try LocalDraftReader.manifest(bytes, as: Draft.self, assetIDs: { $0.images })
        XCTAssertEqual(manifest.digests[id], "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        try data.write(to: image(id))
        XCTAssertEqual(try LocalDraftReader.imageDigest(at: image(id)), manifest.digests[id])
        let tx = LocalFileTransactions(root: root, allowed: ["project.json"])
        let before = try tx.currentRevision("project.json")
        _ = try tx.replace("project.json", with: bytes, matching: before)
        var reader = LocalDraftReader()
        XCTAssertEqual(try load(&reader)?.1[id], data)
        XCTAssertTrue(reader.loadVerified)
        XCTAssertEqual(try tx.retainedVersions(), [bytes])
    }

    func testStreamingDigestAcrossChunksAndInvalidWriterManifest() throws {
        let id = UUID(), extra = UUID()
        let data = Data(repeating: 0x53, count: 150_003)
        let bytes = try encoded([id], images: [id: data])
        let manifest = try LocalDraftReader.manifest(bytes, as: Draft.self, assetIDs: { $0.images })
        try data.write(to: image(id))
        try LocalDraftReader.verifyAssets(manifest.digests, root: root)
        XCTAssertEqual(try LocalDraftReader.imageDigest(at: image(id)), manifest.digests[id])
        XCTAssertThrowsError(try encoded([id], images: [:]))
        XCTAssertThrowsError(try encoded([id], images: [id: Data()]))
        XCTAssertThrowsError(try encoded([id], images: [id: data, extra: data]))
    }

    func testDifferentValidPNGOfSameSizeFailsBeforeDecoderAndDoesNotMutate() throws {
        // Two independently valid 1x1 RGB PNGs, red and blue, with identical byte counts.
        let first = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAAD0lEQVR4AQEEAPv/AP8AAAMBAQCNHeWCAAAAAElFTkSuQmCC"))
        let second = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAAD0lEQVR4AQEEAPv/AAAA/wEDAQB8wnTbAAAAAElFTkSuQmCC"))
        XCTAssertEqual(first.count, second.count)
        XCTAssertNotEqual(first, second)
        let id = UUID()
        let bytes = try encoded([id], images: [id: first])
        try bytes.write(to: project)
        try first.write(to: image(id))
        var reader = LocalDraftReader()
        XCTAssertNotNil(try load(&reader))
        try second.write(to: image(id), options: .atomic)
        var decoded = false
        XCTAssertThrowsError(try load(&reader, decodeAsset: { _, data in
            decoded = true
            return data
        })) { error in
            guard case .checksumMismatch? = error as? LocalDraftReadError else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertFalse(decoded)
        XCTAssertFalse(reader.loadVerified)
        XCTAssertNil(reader.verifiedProjectBytes)
        XCTAssertEqual(try Data(contentsOf: project), bytes)
        XCTAssertEqual(try Data(contentsOf: image(id)), second)
    }

    func testAssetChangedDuringDecoderCannotEnableAutosave() throws {
        let id = UUID()
        let bytes = try encoded([id], images: [id: Data([1, 2])])
        try bytes.write(to: project)
        try Data([1, 2]).write(to: image(id))
        var reader = LocalDraftReader()
        XCTAssertThrowsError(try load(&reader, decodeAsset: { id, data in
            try Data([3, 4]).write(to: self.image(id), options: .atomic)
            return data
        }))
        XCTAssertFalse(reader.loadVerified)
        XCTAssertNil(reader.verifiedProjectBytes)
        XCTAssertEqual(try Data(contentsOf: project), bytes)
        XCTAssertEqual(try Data(contentsOf: image(id)), Data([3, 4]))
    }

    func testLegacyDraftRemainsUnmodifiedAndCanBeExported() throws {
        let id = UUID()
        let legacy = try JSONEncoder().encode(Draft(images: [id]))
        let original = Data([4, 5, 6])
        try legacy.write(to: project)
        try original.write(to: image(id))
        var reader = LocalDraftReader()
        XCTAssertThrowsError(try load(&reader)) { error in
            guard case .legacyProject? = error as? LocalDraftReadError else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertFalse(reader.loadVerified)
        XCTAssertNil(reader.verifiedProjectBytes)
        let export = root.deletingLastPathComponent().appendingPathComponent("\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: export) }
        try SafeArchive.exportDirectory(root, to: export)
        let files = try SafeArchive.readFiles(export, include: { _ in true })
        XCTAssertEqual(files["project.json"], legacy)
        XCTAssertEqual(files["\(id.uuidString).image"], original)
        XCTAssertEqual(try Data(contentsOf: project), legacy)
        XCTAssertEqual(try Data(contentsOf: image(id)), original)
    }

    func testUnsupportedVersionAndMalformedManifestsRefuseBeforeDecode() throws {
        let id = UUID(), extra = UUID()
        let original = Data([9])
        try original.write(to: image(id))
        let valid = try encoded([id], images: [id: original])
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: valid) as? [String: Any])
        let assets = try XCTUnwrap(obj["assets"] as? [[String: Any]])
        let hash = try XCTUnwrap(assets.first?["sha256"] as? String)
        var cases: [[String: Any]] = []
        var unknown = obj; unknown["formatVersion"] = 2; cases.append(unknown)
        var missing = obj; missing["assets"] = [[String: Any]](); cases.append(missing)
        var invalid = obj; invalid["assets"] = [["id": id.uuidString, "sha256": "bad"]]; cases.append(invalid)
        var wrong = obj; wrong["assets"] = [["id": extra.uuidString, "sha256": hash]]; cases.append(wrong)
        var duplicate = obj
        duplicate["document"] = ["images": [id.uuidString, extra.uuidString]]
        duplicate["assets"] = [assets[0], assets[0]]
        cases.append(duplicate)
        var reader = LocalDraftReader()
        for malformed in cases {
            let bytes = try JSONSerialization.data(withJSONObject: malformed)
            try bytes.write(to: project)
            var decoded = false
            XCTAssertThrowsError(try load(&reader, decodeAsset: { _, data in
                decoded = true; return data
            }))
            XCTAssertFalse(decoded)
            XCTAssertFalse(reader.loadVerified)
            XCTAssertEqual(try Data(contentsOf: project), bytes)
            XCTAssertEqual(try Data(contentsOf: image(id)), original)
        }
    }

    func testHistoryRejectsLegacyOrConflictingImmutableImageIDs() throws {
        let id = UUID()
        let first = try encoded([id], images: [id: Data([1])])
        let second = try encoded([id], images: [id: Data([2])])
        let legacy = try JSONEncoder().encode(Draft(images: [id]))
        XCTAssertThrowsError(try LocalDraftReader.combinedDigests([first, second], as: Draft.self, assetIDs: { $0.images }))
        XCTAssertThrowsError(try LocalDraftReader.combinedDigests([first, legacy], as: Draft.self, assetIDs: { $0.images }))
        let digests = try LocalDraftReader.combinedDigests([first, first], as: Draft.self, assetIDs: { $0.images })
        XCTAssertEqual(digests.count, 1)
        try Data([2]).write(to: image(id))
        XCTAssertThrowsError(try LocalDraftReader.verifyAssets(digests, root: root))
        XCTAssertEqual(try Data(contentsOf: image(id)), Data([2]))
    }

    func testRestoreValidatorBlocksTamperedAndLegacyVersionsBeforeMutation() throws {
        let id = UUID()
        let legacy = try JSONEncoder().encode(Draft(images: [id]))
        let original = Data([7])
        try original.write(to: image(id))
        let bytes = try encoded([id], images: [id: original])
        let tx = LocalFileTransactions(root: root, allowed: ["project.json"])
        try legacy.write(to: project)
        let record = try tx.replace("project.json", with: bytes)
        let previous = try tx.currentRevision("project.json")
        func validate(_ prior: Data?, _ replacement: Data) throws {
            let digests = try LocalDraftReader.combinedDigests([prior, replacement].compactMap { $0 },
                as: Draft.self, assetIDs: { $0.images })
            try LocalDraftReader.verifyAssets(digests, root: root)
        }
        XCTAssertThrowsError(try tx.restore(record.id, validateSnapshots: validate))
        XCTAssertEqual(try tx.currentRevision("project.json"), previous)
        XCTAssertEqual(try Data(contentsOf: project), bytes)
        // A new record with fully versioned snapshots, but a replaced image.
        let next = try encoded([], images: [:])
        let secondRecord = try tx.replace("project.json", with: next)
        try Data([8]).write(to: image(id))
        let beforeRestore = try tx.currentRevision("project.json")
        XCTAssertThrowsError(try tx.restore(secondRecord.id, validateSnapshots: validate))
        XCTAssertEqual(try tx.currentRevision("project.json"), beforeRestore)
        XCTAssertEqual(try Data(contentsOf: project), next)
        XCTAssertEqual(try Data(contentsOf: image(id)), Data([8]))
    }

    func testStaleVersionCannotReplaceNewerChecksummedDraft() throws {
        let id = UUID()
        let original = Data([7])
        try original.write(to: image(id))
        let bytes = try encoded([id], images: [id: original])
        let next = try encoded([], images: [:])
        let tx = LocalFileTransactions(root: root, allowed: ["project.json"])
        _ = try tx.replace("project.json", with: bytes)
        let stale = try tx.currentRevision("project.json")
        _ = try tx.replace("project.json", with: next, matching: stale)
        let current = try tx.currentRevision("project.json")
        XCTAssertThrowsError(try tx.replace("project.json", with: bytes, matching: stale))
        XCTAssertEqual(try tx.currentRevision("project.json"), current)
        XCTAssertEqual(try Data(contentsOf: project), next)
        XCTAssertEqual(try Data(contentsOf: image(id)), original)
    }
}
