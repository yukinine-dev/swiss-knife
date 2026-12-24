import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

nonisolated enum LocalDraftReadError: Error, LocalizedError {
    case missingProject, missingAsset, tooManyAssets

    var errorDescription: String? {
        switch self {
        case .missingProject: return "The current draft is missing but earlier draft data still exists."
        case .missingAsset: return "A saved draft image is missing. The draft was not opened."
        case .tooManyAssets: return "The saved draft references more than two images."
        }
    }
}

/// Read-only loader for an app-owned wallpaper draft. No partially loaded
/// project may enable autosave. The caller supplies its document/image decoders.
nonisolated struct LocalDraftReader {
    private(set) var loadVerified = false
    private(set) var verifiedProjectBytes: Data?
    static let projectLimit = 2 * 1024 * 1024
    static let imageLimit = 120 * 1024 * 1024

    mutating func load<Document, Asset>(
        root: URL,
        allowMissingProject: Bool,
        decodeDocument: (Data) throws -> Document,
        assetIDs: (Document) -> [UUID],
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
        let document = try decodeDocument(data)
        let ids = Set(assetIDs(document))
        guard ids.count <= 2 else { throw LocalDraftReadError.tooManyAssets }
        var assets: [UUID: Asset] = [:]
        for id in ids {
            let url = root.appendingPathComponent("\(id.uuidString).image")
            guard let image = try Self.readBounded(url, limit: Self.imageLimit), !image.isEmpty else {
                throw LocalDraftReadError.missingAsset
            }
            assets[id] = try decodeAsset(id, image)
        }
        // Do not publish a document that was replaced while reading its assets.
        guard try Self.readBounded(projectURL, limit: Self.projectLimit) == data else {
            throw FileSafetyError.conflict
        }
        verifiedProjectBytes = data
        loadVerified = true
        return (document, assets)
    }

    /// Check actual bytes from the opened descriptor; a link, FIFO, oversized
    /// file, or replaced path must fail without an unbounded Data allocation.
    static func readBounded(_ url: URL, limit: Int) throws -> Data? {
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
        var data = Data()
        while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            guard chunk.count <= limit - data.count else { throw FileSafetyError.limitExceeded }
            data.append(chunk)
        }
        var final = stat(), path = stat()
        guard data.count == Int(original.st_size), fstat(fd, &final) == 0,
              lstat(url.path, &path) == 0, sameSnapshot(original, final),
              sameSnapshot(original, path) else { throw FileSafetyError.conflict }
        return data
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
