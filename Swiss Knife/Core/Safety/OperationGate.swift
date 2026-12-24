import Foundation

nonisolated enum FileSafetyError: Error, LocalizedError {
    case busy, invalidPath, invalidFile, limitExceeded, insufficientSpace, conflict, damagedBackup, unfinishedOperation

    var errorDescription: String? {
        switch self {
        case .busy: return "Another protected file operation is running."
        case .invalidPath: return "The file path is unsafe or ambiguous."
        case .invalidFile: return "Expected a regular file or a valid archive."
        case .limitExceeded: return "The operation exceeds the configured resource limit."
        case .insufficientSpace: return "Not enough free storage for the operation and its recovery data."
        case .conflict: return "The file has changed since this operation. It was not overwritten."
        case .damagedBackup: return "Recovery data failed its integrity check. No restore was performed."
        case .unfinishedOperation: return "An unfinished operation must be resolved before another write."
        }
    }
}

/// Shared by the protected app-local paths only, not a lock for every legacy system operation.
nonisolated final class OperationGate: @unchecked Sendable {
    static let shared = OperationGate()
    // Serializes composite app-local editor saves (images, project, retention)
    // across editor instances; inner file transactions use `shared` separately.
    static let draftEditor = OperationGate()
    private let lock = NSLock()

    func run<T>(_ body: () throws -> T) throws -> T {
        guard lock.try() else { throw FileSafetyError.busy }
        defer { lock.unlock() }
        return try body()
    }
}

nonisolated enum FileSafety {
    static func relativePath(_ raw: String) throws -> String {
        guard !raw.isEmpty, raw.utf8.count <= 1024, !raw.hasPrefix("/"),
              !raw.contains("\\"), !raw.contains(":"),
              !raw.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw FileSafetyError.invalidPath
        }
        let components = raw.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count <= 32,
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255 }) else {
            throw FileSafetyError.invalidPath
        }
        return raw.precomposedStringWithCanonicalMapping
    }

    static func identity(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }

    static func regularSize(_ url: URL, limit: UInt64) throws -> UInt64 {
        guard url.isFileURL else { throw FileSafetyError.invalidFile }
        let a = try FileManager.default.attributesOfItem(atPath: url.path)
        guard a[.type] as? FileAttributeType == .typeRegular,
              let size = a[.size] as? NSNumber else { throw FileSafetyError.invalidFile }
        guard size.uint64Value <= limit else { throw FileSafetyError.limitExceeded }
        return size.uint64Value
    }

    static func freeSpace(at directory: URL, required: UInt64) throws {
        let attributes = try FileManager.default.attributesOfFileSystem(forPath: directory.path)
        guard let available = attributes[.systemFreeSize] as? NSNumber,
              required <= UInt64.max - 64 * 1024 * 1024,
              available.uint64Value >= required + 64 * 1024 * 1024 else {
            throw FileSafetyError.insufficientSpace
        }
    }

    static func directory(_ url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        guard try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw FileSafetyError.invalidPath
        }
    }
}
