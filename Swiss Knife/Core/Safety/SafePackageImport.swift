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

nonisolated enum PackageImportError: Error, LocalizedError {
    case unsupportedFile, invalidFile, tooLarge, incompleteCopy

    var errorDescription: String? {
        switch self {
        case .unsupportedFile: return "Only local .passthm and .tendies files can be imported."
        case .invalidFile: return "The selected package is not a non-empty regular file."
        case .tooLarge: return "The package exceeds the 256 MiB import limit."
        case .incompleteCopy: return "The package changed or could not be copied completely."
        }
    }
}

/// Copies into the app's own Documents directory. Never overwrites an existing package.
/// Does not unpack, trust, or apply package contents.
nonisolated enum SafePackageImport {
    static let maximumBytes = 256 * 1024 * 1024

    static func copy(from source: URL, to documents: URL) throws -> URL {
        try copy(from: source, to: documents, checkpoint: { _ in })
    }

    // Injectable failure boundary for app-local safety tests.
    static func copy(from source: URL, to documents: URL,
                     capacity: (URL, UInt64) throws -> Void = FileSafety.freeSpace,
                     checkpoint: (URL) throws -> Void) throws -> URL {
        try OperationGate.shared.run {
            try copyExclusively(from: source, to: documents, capacity: capacity, checkpoint: checkpoint)
        }
    }

    private static func copyExclusively(from source: URL, to documents: URL,
                                        capacity: (URL, UInt64) throws -> Void,
                                        checkpoint: (URL) throws -> Void) throws -> URL {
        let ext = source.pathExtension.lowercased()
        guard source.isFileURL, ["passthm", "tendies"].contains(ext) else {
            throw PackageImportError.unsupportedFile
        }
        let fm = FileManager.default
        // Check the opened file, not just the previously inspected path. NONBLOCK
        // prevents a replaced FIFO from blocking the importer before fstat.
        let inputFD = open(source.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard inputFD >= 0 else { throw PackageImportError.invalidFile }
        let input = FileHandle(fileDescriptor: inputFD, closeOnDealloc: true)
        defer { try? input.close() }
        var original = stat()
        guard fstat(inputFD, &original) == 0, original.st_mode & S_IFMT == S_IFREG,
              original.st_size > 0 else { throw PackageImportError.invalidFile }
        guard original.st_size <= Int64(maximumBytes) else { throw PackageImportError.tooLarge }
        let expected = Int(original.st_size)

        try FileSafety.directory(documents)
        try capacity(documents, UInt64(expected))
        let id = UUID().uuidString
        let staging = documents.appendingPathComponent(".import-\(id).partial")
        let destination = documents.appendingPathComponent("Imported-\(id).\(ext)")
        // Exclusive creation cannot truncate an unexpected existing file.
        let outputFD = open(staging.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard outputFD >= 0 else { throw PackageImportError.incompleteCopy }
        // A killed process may leave a .partial file; it is never advertised as a package.
        defer { try? fm.removeItem(at: staging) }
        let output = FileHandle(fileDescriptor: outputFD, closeOnDealloc: true)
        defer { try? output.close() }

        var copied = 0
        var copiedHash = SHA256()
        while let chunk = try input.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            guard chunk.count <= maximumBytes - copied else { throw PackageImportError.tooLarge }
            guard chunk.count <= expected - copied else { throw PackageImportError.incompleteCopy }
            copied += chunk.count
            copiedHash.update(data: chunk)
            try output.write(contentsOf: chunk)
        }
        guard copied == expected else { throw PackageImportError.incompleteCopy }
        try output.synchronize()
        try checkpoint(staging)

        // Read back the synchronized staging bytes before making the file visible.
        try output.seek(toOffset: 0)
        var verified = 0
        var verifiedHash = SHA256()
        while let chunk = try output.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            guard chunk.count <= copied - verified else { throw PackageImportError.incompleteCopy }
            verified += chunk.count
            verifiedHash.update(data: chunk)
        }
        guard verified == copied, verifiedHash.finalize() == copiedHash.finalize() else {
            throw PackageImportError.incompleteCopy
        }

        // Refuse an ordinary concurrent edit or path replacement, even at the
        // same byte count. This is not a trusted snapshot of hostile external storage.
        var inputAfter = stat(), sourcePath = stat()
        guard fstat(inputFD, &inputAfter) == 0, lstat(source.path, &sourcePath) == 0,
              sameSnapshot(original, inputAfter), sameSnapshot(original, sourcePath) else {
            throw PackageImportError.incompleteCopy
        }
        var outputAfter = stat(), stagingPath = stat()
        guard fstat(outputFD, &outputAfter) == 0, lstat(staging.path, &stagingPath) == 0,
              sameSnapshot(outputAfter, stagingPath), outputAfter.st_size == Int64(copied) else {
            throw PackageImportError.incompleteCopy
        }
        try output.close()
        // Move only the verified file within app-owned Documents. Never replace a destination.
        try fm.moveItem(at: staging, to: destination)
        return destination
    }

    private static func sameSnapshot(_ lhs: stat, _ rhs: stat) -> Bool {
        guard lhs.st_mode & S_IFMT == S_IFREG, rhs.st_mode & S_IFMT == S_IFREG,
              lhs.st_dev == rhs.st_dev, lhs.st_ino == rhs.st_ino,
              lhs.st_size == rhs.st_size else { return false }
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
