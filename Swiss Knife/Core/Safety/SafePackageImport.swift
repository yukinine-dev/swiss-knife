import Foundation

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
        try OperationGate.shared.run { try copyExclusively(from: source, to: documents) }
    }

    private static func copyExclusively(from source: URL, to documents: URL) throws -> URL {
        let ext = source.pathExtension.lowercased()
        guard source.isFileURL, ["passthm", "tendies"].contains(ext) else {
            throw PackageImportError.unsupportedFile
        }
        let fm = FileManager.default
        let attributes = try fm.attributesOfItem(atPath: source.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.intValue > 0 else {
            throw PackageImportError.invalidFile
        }
        guard size.int64Value <= Int64(maximumBytes) else { throw PackageImportError.tooLarge }
        try FileSafety.directory(documents)
        try FileSafety.freeSpace(at: documents, required: size.uint64Value)
        let id = UUID().uuidString
        let staging = documents.appendingPathComponent(".import-\(id).partial")
        let destination = documents.appendingPathComponent("Imported-\(id).\(ext)")
        guard fm.createFile(atPath: staging.path, contents: nil) else {
            throw PackageImportError.incompleteCopy
        }
        // A killed process may leave a .partial file; it is never advertised as a package.
        defer { try? fm.removeItem(at: staging) }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: staging)
        defer { try? output.close() }
        var copied = 0
        while let chunk = try input.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            copied += chunk.count
            guard copied <= maximumBytes else { throw PackageImportError.tooLarge }
            try output.write(contentsOf: chunk)
        }
        guard copied == size.intValue else { throw PackageImportError.incompleteCopy }
        try output.synchronize()
        try output.close()
        // Move only the completed file. moveItem fails instead of replacing a destination.
        try fm.moveItem(at: staging, to: destination)
        return destination
    }
}
