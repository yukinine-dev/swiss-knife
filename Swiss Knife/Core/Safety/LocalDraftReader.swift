import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

nonisolated enum LocalDraftReadError: Error, LocalizedError {
    case missingProject, missingAsset, tooManyAssets
    case legacyProject, unsupportedVersion, invalidManifest, checksumMismatch

    var errorDescription: String? {
        switch self {
        case .missingProject: return "The current draft is missing but earlier draft data still exists."
        case .missingAsset: return "A saved draft image is missing. The draft was not opened."
        case .tooManyAssets: return "The saved draft references more than two images."
        case .legacyProject: return "The saved draft has no verified image checksums. Export or archive it from App Recovery; it was not migrated."
        case .unsupportedVersion: return "This draft format is unsupported. The saved files were not migrated."
        case .invalidManifest: return "The saved image checksum manifest is incomplete or invalid."
        case .checksumMismatch: return "A saved draft image does not match its SHA-256 checksum."
        }
    }
}

/// Versioned, app-local draft snapshot. The document and exact image digests
/// travel together in the same journaled project.json, not in a sidecar.
private nonisolated struct LocalDraftEnvelope<Document: Codable>: Codable {
    let formatVersion: Int
    let document: Document
    let assets: [LocalDraftAssetDigest]
}

private nonisolated struct LocalDraftAssetDigest: Codable {
    let id: UUID
    let sha256: String
}

private nonisolated struct LocalDraftFormatHeader: Decodable {
    let formatVersion: Int?
}

/// Read-only loader for an app-owned wallpaper draft. No partially loaded
/// project may enable autosave. The caller supplies its document/image decoders.
nonisolated struct LocalDraftReader {
    private(set) var loadVerified = false
    private(set) var verifiedProjectBytes: Data?
    static let projectLimit = 2 * 1024 * 1024
    static let imageLimit = 120 * 1024 * 1024

    static let formatVersion = 1

    /// Encode from the bytes that will be verified on disk before publication.
    static func encode<Document: Codable>(
        _ document: Document, assetIDs: (Document) -> [UUID], images: [UUID: Data]
    ) throws -> Data {
        let ids = Set(assetIDs(document))
        guard ids.count <= 2 else { throw LocalDraftReadError.tooManyAssets }
        guard ids == Set(images.keys) else { throw LocalDraftReadError.invalidManifest }
        let assets = try ids.sorted { $0.uuidString < $1.uuidString }.map { id in
            guard let data = images[id], !data.isEmpty, data.count <= imageLimit else {
                throw FileSafetyError.invalidFile
            }
            return LocalDraftAssetDigest(id: id, sha256: digest(data))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(LocalDraftEnvelope(formatVersion: formatVersion, document: document, assets: assets))
        guard bytes.count <= projectLimit else { throw FileSafetyError.limitExceeded }
        return bytes
    }

    /// Reject old or unknown formats; never infer a trusted checksum from old
    /// on-disk files. Every unique referenced image must have exactly one digest.
    static func manifest<Document: Codable>(
        _ bytes: Data, as _: Document.Type,
        assetIDs: (Document) -> [UUID], validateDocument: (Document) throws -> Void = { _ in }
    ) throws -> (document: Document, digests: [UUID: String]) {
        guard bytes.count <= projectLimit else { throw FileSafetyError.limitExceeded }
        let decoder = JSONDecoder()
        let header = try decoder.decode(LocalDraftFormatHeader.self, from: bytes)
        guard let version = header.formatVersion else { throw LocalDraftReadError.legacyProject }
        guard version == formatVersion else { throw LocalDraftReadError.unsupportedVersion }
        let envelope = try decoder.decode(LocalDraftEnvelope<Document>.self, from: bytes)
        try validateDocument(envelope.document)
        let ids = Set(assetIDs(envelope.document))
        guard ids.count <= 2 else { throw LocalDraftReadError.tooManyAssets }
        guard envelope.assets.count == ids.count else { throw LocalDraftReadError.invalidManifest }
        var digests: [UUID: String] = [:]
        for asset in envelope.assets {
            guard ids.contains(asset.id), validDigest(asset.sha256), digests[asset.id] == nil else {
                throw LocalDraftReadError.invalidManifest
            }
            digests[asset.id] = asset.sha256
        }
        return (envelope.document, digests)
    }

    /// An image ID is immutable across current and retained versions. Do not
    /// rotate a legacy, invalid, or internally conflicting history.
    static func combinedDigests<Document: Codable>(
        _ versions: [Data], as type: Document.Type,
        assetIDs: (Document) -> [UUID], validateDocument: (Document) throws -> Void = { _ in }
    ) throws -> [UUID: String] {
        var combined: [UUID: String] = [:]
        for bytes in versions {
            let manifest = try Self.manifest(bytes, as: type, assetIDs: assetIDs, validateDocument: validateDocument)
            for (id, hash) in manifest.digests {
                if let existing = combined[id], existing != hash { throw LocalDraftReadError.checksumMismatch }
                combined[id] = hash
            }
        }
        return combined
    }

    /// Stream one bounded file at a time rather than holding all retained
    /// image bytes in memory during integrity checks.
    static func verifyAssets(_ digests: [UUID: String], root: URL) throws {
        var remaining = 512 * 1024 * 1024
        for (id, hash) in digests {
            let url = root.appendingPathComponent("\(id.uuidString).image")
            guard let actual = try digestFile(at: url, limit: min(imageLimit, remaining)) else {
                throw LocalDraftReadError.missingAsset
            }
            guard actual.sha256 == hash else { throw LocalDraftReadError.checksumMismatch }
            remaining -= actual.count
        }
    }

    static func imageDigest(at url: URL) throws -> String? {
        try digestFile(at: url, limit: imageLimit)?.sha256
    }

    private static func digestFile(at url: URL, limit: Int) throws -> (sha256: String, count: Int)? {
        var hasher = SHA256()
        guard let count = try readChunks(url, limit: limit, consume: { hasher.update(data: $0) }) else { return nil }
        guard count > 0 else { throw LocalDraftReadError.missingAsset }
        return (hasher.finalize().map { String(format: "%02x", $0) }.joined(), count)
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func validDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }

    mutating func load<Document: Codable, Asset>(
        root: URL,
        allowMissingProject: Bool,
        documentType: Document.Type,
        assetIDs: (Document) -> [UUID],
        validateDocument: (Document) throws -> Void = { _ in },
        decodeAsset: (UUID, Data) throws -> Asset
    ) throws -> (Document, [UUID: Asset])? {
        loadVerified = false
        verifiedProjectBytes = nil
        guard root.isFileURL else { throw FileSafetyError.invalidPath }
        var attributes = stat()
        if lstat(root.path, &attributes) != 0 {
            guard errno == ENOENT else { throw FileSafetyError.invalidPath }
            guard allowMissingProject else { throw LocalDraftReadError.missingProject }
            loadVerified = true
            return nil
        }
        guard attributes.st_mode & S_IFMT == S_IFDIR else { throw FileSafetyError.invalidPath }
        let projectURL = root.appendingPathComponent("project.json")
        guard let data = try Self.readBounded(projectURL, limit: Self.projectLimit) else {
            guard allowMissingProject else { throw LocalDraftReadError.missingProject }
            loadVerified = true
            return nil
        }
        let manifest = try Self.manifest(data, as: documentType, assetIDs: assetIDs, validateDocument: validateDocument)
        var assets: [UUID: Asset] = [:]
        for (id, hash) in manifest.digests {
            let url = root.appendingPathComponent("\(id.uuidString).image")
            guard let image = try Self.readBounded(url, limit: Self.imageLimit), !image.isEmpty else {
                throw LocalDraftReadError.missingAsset
            }
            guard Self.digest(image) == hash else { throw LocalDraftReadError.checksumMismatch }
            assets[id] = try decodeAsset(id, image)
        }
        // An image can change during another image's decoding. Never publish
        // a draft whose on-disk images or project changed while opening it.
        try Self.verifyAssets(manifest.digests, root: root)
        guard try Self.readBounded(projectURL, limit: Self.projectLimit) == data else {
            throw FileSafetyError.conflict
        }
        verifiedProjectBytes = data
        loadVerified = true
        return (manifest.document, assets)
    }

    /// Check actual bytes from the opened descriptor; a link, FIFO, oversized
    /// file, or replaced path must fail without an unbounded Data allocation.
    static func readBounded(_ url: URL, limit: Int) throws -> Data? {
        var data = Data()
        guard try readChunks(url, limit: limit, consume: { data.append($0) }) != nil else { return nil }
        return data
    }

    private static func readChunks(_ url: URL, limit: Int, consume: (Data) -> Void) throws -> Int? {
        guard url.isFileURL, limit >= 0 else { throw FileSafetyError.invalidFile }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw FileSafetyError.invalidFile }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var original = stat()
        guard fstat(fd, &original) == 0, original.st_mode & S_IFMT == S_IFREG,
              original.st_nlink == 1, original.st_size >= 0 else {
            throw FileSafetyError.invalidFile
        }
        guard original.st_size <= Int64(limit) else { throw FileSafetyError.limitExceeded }
        var count = 0
        while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            guard chunk.count <= limit - count else { throw FileSafetyError.limitExceeded }
            count += chunk.count
            consume(chunk)
        }
        var final = stat(), path = stat()
        guard count == Int(original.st_size), fstat(fd, &final) == 0,
              lstat(url.path, &path) == 0, sameSnapshot(original, final),
              sameSnapshot(original, path) else { throw FileSafetyError.conflict }
        return count
    }

    private static func sameSnapshot(_ lhs: stat, _ rhs: stat) -> Bool {
        guard lhs.st_mode & S_IFMT == S_IFREG, rhs.st_mode & S_IFMT == S_IFREG,
              lhs.st_dev == rhs.st_dev, lhs.st_ino == rhs.st_ino,
              lhs.st_nlink == rhs.st_nlink, lhs.st_size == rhs.st_size else { return false }
        #if canImport(Darwin)
        return lhs.st_mtimespec.tv_sec == rhs.st_mtimespec.tv_sec &&
            lhs.st_mtimespec.tv_nsec == rhs.st_mtimespec.tv_nsec &&
            lhs.st_ctimespec.tv_sec == rhs.st_ctimespec.tv_sec &&
            lhs.st_ctimespec.tv_nsec == rhs.st_ctimespec.tv_nsec
        #else
        return lhs.st_mtim.tv_sec == rhs.st_mtim.tv_sec &&
            lhs.st_mtim.tv_nsec == rhs.st_mtim.tv_nsec &&
            lhs.st_ctim.tv_sec == rhs.st_ctim.tv_sec &&
            lhs.st_ctim.tv_nsec == rhs.st_ctim.tv_nsec
        #endif
    }
}
