import Foundation
import ZIPFoundation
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

nonisolated struct ArchiveBudget: Sendable {
    var compressed: UInt64 = 256 * 1024 * 1024
    var entry: UInt64 = 128 * 1024 * 1024
    var expanded: UInt64 = 512 * 1024 * 1024
    var count: Int = 4096
}

nonisolated struct ArchivePathIndex {
    private var paths: [String: Bool] = [:]
    // Includes implicit directories, not just directory entries. Store the raw
    // spelling as bytes because Swift String equality ignores canonical Unicode differences.
    private var directorySpellings: [String: [UInt8]] = [:]

    mutating func insert(_ raw: String, directory: Bool) throws -> String {
        let rawPath = directory && raw.hasSuffix("/") ? String(raw.dropLast()) : raw
        let path = try FileSafety.relativePath(rawPath)
        let key = FileSafety.identity(path)
        guard paths[key] == nil, directory || directorySpellings[key] == nil else {
            throw FileSafetyError.invalidPath
        }
        let parts = key.split(separator: "/")
        let rawParts = rawPath.split(separator: "/")
        for depth in 1...parts.count where depth < parts.count || directory {
            let parent = parts.prefix(depth).joined(separator: "/")
            let spelling = Array(rawParts.prefix(depth).joined(separator: "/").utf8)
            guard paths[parent] != false else { throw FileSafetyError.invalidPath }
            if let previous = directorySpellings[parent], previous != spelling {
                throw FileSafetyError.invalidPath
            }
            directorySpellings[parent] = spelling
        }
        paths[key] = directory
        return path
    }
}

/// Validates the whole directory before creating output. Streaming checks do not trust declared sizes.
nonisolated enum SafeArchive {
    private struct Checked {
        let archive: Archive
        let entries: [(Entry, String)]
        let expanded: UInt64
    }

    private static func check(_ url: URL, budget: ArchiveBudget) throws -> Checked {
        let size = try FileSafety.regularSize(url, limit: budget.compressed)
        guard size > 0 else { throw FileSafetyError.invalidFile }
        let expectedCount = try entryCount(url, size: size, budget: budget)
        let archive = try Archive(url: url, accessMode: .read)
        var index = ArchivePathIndex()
        var entries: [(Entry, String)] = []
        var total: UInt64 = 0
        for entry in archive {
            guard entries.count < budget.count, entry.type != .symlink else { throw FileSafetyError.limitExceeded }
            let path = try index.insert(entry.path, directory: entry.type == .directory)
            guard entry.uncompressedSize <= budget.entry,
                  entry.uncompressedSize <= budget.expanded - total else { throw FileSafetyError.limitExceeded }
            if entry.type == .directory && entry.uncompressedSize != 0 { throw FileSafetyError.invalidFile }
            total += entry.uncompressedSize
            entries.append((entry, path))
        }
        guard entries.count == expectedCount else { throw FileSafetyError.invalidFile }
        return Checked(archive: archive, entries: entries, expanded: total)
    }

    /// Small packages do not need multi-disk ZIP or ZIP64. Check the declared count
    /// because ZIPFoundation's iterator can stop early on a damaged directory entry.
    private static func entryCount(_ url: URL, size: UInt64, budget: ArchiveBudget) throws -> Int {
        guard size >= 22 else { throw FileSafetyError.invalidFile }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let length = min(size, 65_557)
        try file.seek(toOffset: size - length)
        guard let data = try file.read(upToCount: Int(length)), data.count == Int(length) else {
            throw FileSafetyError.invalidFile
        }
        let bytes = [UInt8](data)
        func u16(_ i: Int) -> UInt64 { UInt64(bytes[i]) | UInt64(bytes[i + 1]) << 8 }
        func u32(_ i: Int) -> UInt64 { u16(i) | u16(i + 2) << 16 }
        for i in stride(from: bytes.count - 22, through: 0, by: -1) {
            guard u32(i) == 0x06054b50, i + 22 + Int(u16(i + 20)) == bytes.count else { continue }
            let count = u16(i + 10)
            guard u16(i + 4) == 0, u16(i + 6) == 0, u16(i + 8) == count,
                  count > 0, count < 0xffff, budget.count > 0, count <= UInt64(budget.count),
                  u32(i + 12) < 0xffffffff, u32(i + 16) < 0xffffffff,
                  u32(i + 12) + u32(i + 16) == size - length + UInt64(i) else {
                throw FileSafetyError.invalidFile
            }
            return Int(count)
        }
        throw FileSafetyError.invalidFile
    }

    static func validate(_ url: URL, budget: ArchiveBudget = ArchiveBudget()) throws {
        _ = try check(url, budget: budget)
    }

    private static func isMetadata(_ path: String) -> Bool {
        let components = path.split(separator: "/")
        return components.first == "__MACOSX" || components.contains { $0 == ".DS_Store" || $0.hasPrefix("._") }
    }

    private static func stream(_ entry: Entry, from archive: Archive, limit: UInt64,
                               consume: (Data) throws -> Void) throws {
        var actual: UInt64 = 0
        let checksum = try archive.extract(entry, bufferSize: 64 * 1024, skipCRC32: false) { chunk in
            guard UInt64(chunk.count) <= limit - actual,
                  UInt64(chunk.count) <= entry.uncompressedSize - actual else { throw FileSafetyError.limitExceeded }
            actual += UInt64(chunk.count)
            try consume(chunk)
        }
        guard actual == entry.uncompressedSize, checksum == entry.checksum else { throw FileSafetyError.invalidFile }
    }

    static func extract(_ url: URL, to destination: URL, budget: ArchiveBudget = ArchiveBudget()) throws {
        try OperationGate.shared.run {
            let checked = try check(url, budget: budget)
            let fm = FileManager.default
            try FileSafety.directory(destination)
            guard try fm.contentsOfDirectory(atPath: destination.path).isEmpty else { throw FileSafetyError.conflict }
            try FileSafety.freeSpace(at: destination, required: checked.expanded)
            let staging = destination.deletingLastPathComponent().appendingPathComponent(".extract-\(UUID().uuidString)")
            try FileSafety.directory(staging)
            defer { try? fm.removeItem(at: staging) }
            for (entry, path) in checked.entries {
                if isMetadata(path) { continue }
                let output = staging.appendingPathComponent(path)
                if entry.type == .directory {
                    try FileSafety.directory(output)
                    continue
                }
                try FileSafety.directory(output.deletingLastPathComponent())
                guard fm.createFile(atPath: output.path, contents: nil) else { throw FileSafetyError.invalidFile }
                let handle = try FileHandle(forWritingTo: output)
                do {
                    try stream(entry, from: checked.archive, limit: budget.entry) { try handle.write(contentsOf: $0) }
                    try handle.synchronize()
                    try handle.close()
                } catch {
                    try? handle.close()
                    throw error
                }
            }
            // Publish only a complete validated workspace; never replace existing contents.
            guard try fm.contentsOfDirectory(atPath: destination.path).isEmpty else { throw FileSafetyError.conflict }
            try fm.removeItem(at: destination)
            try fm.moveItem(at: staging, to: destination)
        }
    }

    static func readFiles(_ url: URL, memoryLimit: UInt64 = 64 * 1024 * 1024,
                          include: (String) -> Bool) throws -> [String: Data] {
        try OperationGate.shared.run {
            let checked = try check(url, budget: ArchiveBudget())
            var result: [String: Data] = [:]
            var remaining = memoryLimit
            for (entry, path) in checked.entries where entry.type == .file && !isMetadata(path) && include(path) {
                guard entry.uncompressedSize <= remaining else { throw FileSafetyError.limitExceeded }
                var bytes = Data()
                try stream(entry, from: checked.archive, limit: remaining) { bytes.append($0) }
                remaining -= UInt64(bytes.count)
                result[path] = bytes
            }
            return result
        }
    }

    private struct ExportFile: Equatable {
        let rawPath: String
        let rawSpelling: [UInt8]
        let size: UInt64
        let digest: [UInt8]
    }

    private static func exportManifest(_ root: URL, budget: ArchiveBudget) throws -> [String: ExportFile] {
        let fm = FileManager.default
        var incomplete = false
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: nil, options: [],
                                         errorHandler: { _, _ in
            incomplete = true
            return false
        }) else { throw FileSafetyError.invalidPath }
        let rootComponents = root.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        var files: [String: ExportFile] = [:]
        var index = ArchivePathIndex()
        var total: UInt64 = 0
        var count = 0
        for case let url as URL in walker {
            guard count < budget.count else { throw FileSafetyError.limitExceeded }
            count += 1
            let attributes = try fm.attributesOfItem(atPath: url.path)
            let type = attributes[.type] as? FileAttributeType
            guard type == .typeDirectory || type == .typeRegular else {
                throw FileSafetyError.invalidFile
            }
            let directory = type == .typeDirectory
            // macOS may enumerate /var paths using a different spelling from
            // the /private/var root. Compare resolved components, not lengths
            // of two unrelated path strings. Never follow a final symlink.
            let components = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            guard components.count > rootComponents.count,
                  Array(components.prefix(rootComponents.count)) == rootComponents else {
                throw FileSafetyError.invalidPath
            }
            let relative = components.dropFirst(rootComponents.count).joined(separator: "/")
            let normalized = try index.insert(relative, directory: directory)
            if directory { continue }
            let size = try FileSafety.regularSize(url, limit: budget.entry)
            guard size <= budget.expanded - total else { throw FileSafetyError.limitExceeded }
            total += size
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var hash = SHA256()
            var actual: UInt64 = 0
            while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
                guard UInt64(chunk.count) <= size - actual else { throw FileSafetyError.conflict }
                actual += UInt64(chunk.count)
                hash.update(data: chunk)
            }
            guard actual == size else { throw FileSafetyError.conflict }
            files[normalized] = ExportFile(rawPath: relative, rawSpelling: Array(relative.utf8),
                                           size: size, digest: Array(hash.finalize()))
        }
        guard !incomplete, !files.isEmpty else { throw FileSafetyError.invalidFile }
        return files
    }

    private static func requireAbsent(_ url: URL) throws {
        var attributes = stat()
        guard lstat(url.path, &attributes) != 0, errno == ENOENT else {
            throw FileSafetyError.conflict
        }
    }

    /// Export all regular files in an app-owned recovery directory, including
    /// retained image assets. Callers must provide a new destination outside it.
    static func exportDirectory(_ root: URL, to destination: URL) throws {
        try exportDirectory(root, to: destination, checkpoint: {}, afterVerifiedExport: {})
    }

    /// The callback (if any) runs under the same cooperative lock as export,
    /// after the archive has been verified and published.
    static func exportDirectory(_ root: URL, to destination: URL,
                                checkpoint: () throws -> Void = {},
                                afterVerifiedExport: () throws -> Void) throws {
        try OperationGate.shared.run {
            let fm = FileManager.default
            try FileSafety.directory(root)
            guard destination.isFileURL else { throw FileSafetyError.invalidPath }
            // Inspect the final destination before resolving symlinks, including dangling links.
            try requireAbsent(destination)
            let source = root.resolvingSymlinksInPath().standardizedFileURL
            let output = destination.resolvingSymlinksInPath().standardizedFileURL
            try requireAbsent(output)
            let sourceKey = FileSafety.identity(source.path)
            let outputKey = FileSafety.identity(output.path)
            guard outputKey != sourceKey, !outputKey.hasPrefix(sourceKey + "/") else {
                throw FileSafetyError.conflict
            }
            let budget = ArchiveBudget()
            let expected = try exportManifest(source, budget: budget)
            let total = expected.values.reduce(UInt64(0)) { $0 + $1.size }
            try FileSafety.directory(output.deletingLastPathComponent())
            try FileSafety.freeSpace(at: output.deletingLastPathComponent(), required: total)
            let temporary = output.deletingLastPathComponent().appendingPathComponent(".backup-\(UUID().uuidString).zip")
            defer { try? fm.removeItem(at: temporary) }
            do {
                let archive = try Archive(url: temporary, accessMode: .create)
                for file in expected.values.sorted(by: { $0.rawPath < $1.rawPath }) {
                    try archive.addEntry(with: file.rawPath, relativeTo: source, compressionMethod: .deflate, bufferSize: 64 * 1024)
                }
            }
            let written = try FileHandle(forWritingTo: temporary)
            do {
                try written.synchronize()
                try written.close()
            } catch {
                try? written.close()
                throw error
            }
            try checkpoint()
            let checked = try check(temporary, budget: budget)
            // A valid CRC alone does not establish that the exported bytes
            // match the source snapshot. Verify the complete file set and SHA-256.
            var seen = Set<String>()
            for (entry, path) in checked.entries where entry.type == .file {
                guard let file = expected[path], seen.insert(path).inserted,
                      entry.uncompressedSize == file.size else { throw FileSafetyError.damagedBackup }
                var hash = SHA256()
                try stream(entry, from: checked.archive, limit: budget.entry) { hash.update(data: $0) }
                guard Array(hash.finalize()) == file.digest else { throw FileSafetyError.damagedBackup }
            }
            guard seen == Set(expected.keys), try exportManifest(source, budget: budget) == expected else {
                throw FileSafetyError.conflict
            }
            try requireAbsent(destination)
            try requireAbsent(output)
            try fm.moveItem(at: temporary, to: output)
            try afterVerifiedExport()
        }
    }

}
