import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

nonisolated struct LocalFileRecord: Codable, Identifiable, Sendable {
    enum State: String, Codable, Sendable {
        case prepared, writing, committed, reverting, reverted
        var unfinished: Bool { self == .prepared || self == .writing || self == .reverting }
    }
    var schema = 1
    let id: UUID
    let createdAt: Date
    let target: String
    let originalHash: String?
    let replacementHash: String
    let permissions: Int?
    var state: State
}

/// Deliberately limited to named, app-owned files directly inside a trusted root.
/// Never routes through privileged file access, and does not back up system tweaks.
nonisolated final class LocalFileTransactions {
    private let root: URL
    private let allowed: Set<String>
    private let checkpoint: (String) throws -> Void
    private let capacity: (URL, UInt64) throws -> Void
    private let maximumFile: UInt64 = 2 * 1024 * 1024
    private let maximumRecovery: UInt64 = 64 * 1024 * 1024
    private var journal: URL { root.appendingPathComponent(".operations", isDirectory: true) }

    init(root: URL, allowed: Set<String>, checkpoint: @escaping (String) throws -> Void = { _ in },
         capacity: @escaping (URL, UInt64) throws -> Void = FileSafety.freeSpace) {
        self.root = root
        self.allowed = allowed
        self.checkpoint = checkpoint
        self.capacity = capacity
    }

    func records() throws -> [LocalFileRecord] {
        try OperationGate.shared.run { try readRecords() }
    }

    private func readRecords() throws -> [LocalFileRecord] {
        try FileSafety.directory(root)
        try FileSafety.directory(journal)
        let urls = try FileManager.default.contentsOfDirectory(at: journal, includingPropertiesForKeys: nil)
        guard urls.count <= 4096 else { throw FileSafetyError.limitExceeded }
        return try urls.filter { !$0.lastPathComponent.hasPrefix(".preparing-") && !$0.lastPathComponent.hasPrefix(".retired-") }.map { directory in
            guard let id = UUID(uuidString: directory.lastPathComponent),
                  try FileManager.default.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else {
                throw FileSafetyError.damagedBackup
            }
            let url = directory.appendingPathComponent("record.json")
            _ = try FileSafety.regularSize(url, limit: 64 * 1024)
            let record = try JSONDecoder().decode(LocalFileRecord.self, from: Data(contentsOf: url))
            guard record.schema == 1, record.id == id,
                  record.permissions.map({ $0 >= 0 && $0 <= 0o777 }) ?? true else { throw FileSafetyError.damagedBackup }
            _ = try targetURL(record.target)
            return record
        }.sorted { $0.createdAt < $1.createdAt }
    }

    @discardableResult
    func replace(_ name: String, with data: Data) throws -> LocalFileRecord {
        try OperationGate.shared.run {
            let previous = try readRecords()
            guard !previous.contains(where: { $0.state.unfinished }) else { throw FileSafetyError.unfinishedOperation }
            guard UInt64(data.count) <= maximumFile else { throw FileSafetyError.limitExceeded }
            let target = try targetURL(name)
            let original = try existing(target)
            let bytes = UInt64(data.count + (original?.count ?? 0))
            guard try recoveryBytes() + bytes <= maximumRecovery else { throw FileSafetyError.limitExceeded }
            try capacity(root, bytes * 3 + 64 * 1024)
            let permissions = original == nil ? nil : (try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions] as? NSNumber)?.intValue
            var record = LocalFileRecord(id: UUID(), createdAt: Date(), target: name,
                                         originalHash: original.map(Self.digest), replacementHash: Self.digest(data),
                                         permissions: permissions, state: .prepared)
            let temporary = journal.appendingPathComponent(".preparing-\(record.id.uuidString)")
            let directory = operationDirectory(record.id)
            try FileSafety.directory(temporary)
            // No target has been touched yet; an interrupted preparation is an inert orphan.
            if let original { try persist(original, at: temporary.appendingPathComponent("original.bin")) }
            try persist(data, at: temporary.appendingPathComponent("replacement.bin"))
            try persist(JSONEncoder().encode(record), at: temporary.appendingPathComponent("record.json"))
            try FileManager.default.moveItem(at: temporary, to: directory)
            try checkpoint("prepared")
            // Check for external edits after the snapshot, before writing the intent.
            guard try existing(target) == original else { throw FileSafetyError.conflict }
            record.state = .writing
            try saveRecord(record)
            try checkpoint("writing")
            try persist(data, at: target, permissions: permissions)
            try checkpoint("replaced")
            guard try existing(target) == data else { throw FileSafetyError.conflict }
            record.state = .committed
            try saveRecord(record)
            return record
        }
    }

    func restore(_ id: UUID) throws {
        try OperationGate.shared.run {
            guard var record = try readRecords().first(where: { $0.id == id }) else { throw FileSafetyError.damagedBackup }
            guard record.state != .reverted else { return }
            let target = try targetURL(record.target)
            let directory = operationDirectory(id)
            let replacement = try verified(directory.appendingPathComponent("replacement.bin"), hash: record.replacementHash)
            let original = try record.originalHash.map { try verified(directory.appendingPathComponent("original.bin"), hash: $0) }
            let current = try existing(target)
            // The original means interruption before replacement or after an earlier restore.
            guard current == replacement || current == original else { throw FileSafetyError.conflict }
            try capacity(root, UInt64(original?.count ?? 0) * 2 + 64 * 1024)
            record.state = .reverting
            try saveRecord(record)
            try checkpoint("reverting")
            // Recheck immediately before the atomic replacement; not a CAS against other processes.
            guard try existing(target) == current else { throw FileSafetyError.conflict }
            if let original {
                try persist(original, at: target, permissions: record.permissions)
            } else if current != nil {
                try FileManager.default.removeItem(at: target)
            }
            try checkpoint("restored")
            guard try existing(target) == original else { throw FileSafetyError.conflict }
            record.state = .reverted
            try saveRecord(record)
        }
    }

    /// Retire only terminal records. Unfinished operations prevent rotation entirely.
    func pruneCompleted(keeping count: Int) throws {
        try OperationGate.shared.run {
            guard count >= 1 else { throw FileSafetyError.invalidPath }
            let records = try readRecords()
            guard !records.contains(where: { $0.state.unfinished }) else { throw FileSafetyError.unfinishedOperation }
            for record in records.dropLast(count) {
                let retired = journal.appendingPathComponent(".retired-\(record.id.uuidString)")
                try FileManager.default.moveItem(at: operationDirectory(record.id), to: retired)
                try FileManager.default.removeItem(at: retired)
            }
        }
    }

    func retainedVersions() throws -> [Data] {
        try OperationGate.shared.run {
            var versions: [Data] = []
            for record in try readRecords() {
                let directory = operationDirectory(record.id)
                if let hash = record.originalHash {
                    versions.append(try verified(directory.appendingPathComponent("original.bin"), hash: hash))
                }
                versions.append(try verified(directory.appendingPathComponent("replacement.bin"), hash: record.replacementHash))
            }
            return versions
        }
    }

    private func targetURL(_ name: String) throws -> URL {
        guard allowed.contains(name), !name.contains("/"), try FileSafety.relativePath(name) == name else {
            throw FileSafetyError.invalidPath
        }
        return root.appendingPathComponent(name)
    }

    private func existing(_ url: URL) throws -> Data? {
        do {
            _ = try FileSafety.regularSize(url, limit: maximumFile)
            return try Data(contentsOf: url)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
            (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) { return nil }
    }

    private func verified(_ url: URL, hash: String) throws -> Data {
        guard let data = try existing(url), Self.digest(data) == hash else { throw FileSafetyError.damagedBackup }
        return data
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func operationDirectory(_ id: UUID) -> URL { journal.appendingPathComponent(id.uuidString) }

    private func saveRecord(_ record: LocalFileRecord) throws {
        try persist(JSONEncoder().encode(record), at: operationDirectory(record.id).appendingPathComponent("record.json"))
    }

    private func persist(_ data: Data, at url: URL, permissions: Int? = nil) throws {
        if FileManager.default.fileExists(atPath: url.path) { _ = try FileSafety.regularSize(url, limit: maximumFile) }
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: permissions ?? 0o600], ofItemAtPath: url.path)
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.synchronize()
        guard try Data(contentsOf: url) == data else { throw FileSafetyError.damagedBackup }
    }

    private func recoveryBytes() throws -> UInt64 {
        guard let walker = FileManager.default.enumerator(at: journal, includingPropertiesForKeys: nil) else {
            throw FileSafetyError.invalidPath
        }
        var total: UInt64 = 0
        for case let url as URL in walker {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            if attributes[.type] as? FileAttributeType == .typeDirectory { continue }
            let bytes = try FileSafety.regularSize(url, limit: maximumRecovery)
            guard bytes <= maximumRecovery - total else { throw FileSafetyError.limitExceeded }
            total += bytes
        }
        return total
    }
}
