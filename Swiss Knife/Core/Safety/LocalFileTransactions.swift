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

nonisolated struct LocalFileRecord: Codable, Identifiable, Equatable, Sendable {
    enum State: String, Codable, Equatable, Sendable {
        case prepared, writing, committed, reverting, reverted
        var unfinished: Bool { self == .prepared || self == .writing || self == .reverting }
    }
    var schema = 2
    let id: UUID
    let createdAt: Date
    let target: String
    let originalHash: String?
    // Explicit evidence of prior presence; legacy records lack this field.
    let originalExisted: Bool?
    let replacementHash: String
    let permissions: Int?
    var state: State
}

/// A cooperative editor's exact opened version, including retained journal history.
nonisolated struct LocalFileRevision: Equatable, Sendable {
    fileprivate let rootPath: String
    fileprivate let target: String
    fileprivate let contents: Data?
    fileprivate let history: [LocalFileRecord]

    var hasUnfinishedOperation: Bool { history.contains { $0.state.unfinished } }
    var hasHistory: Bool { !history.isEmpty }
    var hasActiveHistory: Bool { history.contains { $0.state != .reverted } }
    var projectBytes: Data? { contents }
}

nonisolated enum LocalDraftRevisionError: Error, LocalizedError {
    case changed
    var errorDescription: String? {
        "A newer local draft was found. Autosave stopped; reload the saved draft."
    }
}

/// Deliberately limited to named, app-owned files directly inside a trusted root.
/// Never routes through privileged file access, and does not back up system tweaks.
nonisolated final class LocalFileTransactions {
    private let root: URL
    private let allowed: Set<String>
    private let checkpoint: (String) throws -> Void
    private let capacity: (URL, UInt64) throws -> Void
    private let directorySync: (URL) throws -> Void
    private let maximumFile: UInt64 = 2 * 1024 * 1024
    private let maximumRecovery: UInt64 = 64 * 1024 * 1024
    private var journal: URL { root.appendingPathComponent(".operations", isDirectory: true) }

    init(root: URL, allowed: Set<String>, checkpoint: @escaping (String) throws -> Void = { _ in },
         capacity: @escaping (URL, UInt64) throws -> Void = FileSafety.freeSpace,
         directorySync: @escaping (URL) throws -> Void = LocalFileTransactions.synchronizeDirectory) {
        self.root = root
        self.allowed = allowed
        self.checkpoint = checkpoint
        self.capacity = capacity
        self.directorySync = directorySync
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
                  directory.lastPathComponent == id.uuidString,
                  try FileManager.default.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else {
                throw FileSafetyError.damagedBackup
            }
            let url = directory.appendingPathComponent("record.json")
            guard let metadata = try LocalDraftReader.readBounded(url, limit: 64 * 1024) else {
                throw FileSafetyError.damagedBackup
            }
            let record = try JSONDecoder().decode(LocalFileRecord.self, from: metadata)
            guard (record.schema == 1 || record.schema == 2), record.id == id,
                  Self.validDigest(record.replacementHash),
                  record.originalHash.map(Self.validDigest) ?? true,
                  record.permissions.map({ $0 >= 0 && $0 <= 0o777 }) ?? true else {
                throw FileSafetyError.damagedBackup
            }
            if record.schema == 2 {
                guard record.originalExisted == (record.originalHash != nil) else {
                    throw FileSafetyError.damagedBackup
                }
            } else if record.originalExisted != nil {
                throw FileSafetyError.damagedBackup
            }
            _ = try targetURL(record.target)
            return record
        }.sorted { $0.createdAt < $1.createdAt }
    }

    private func revision(_ name: String, contents: Data?, history: [LocalFileRecord]) -> LocalFileRevision {
        LocalFileRevision(rootPath: root.resolvingSymlinksInPath().standardizedFileURL.path,
                          target: name, contents: contents,
                          history: history.sorted { $0.id.uuidString < $1.id.uuidString })
    }

    /// The bytes and journal are read under the same cooperative lock.
    func currentRevision(_ name: String) throws -> LocalFileRevision {
        try OperationGate.shared.run {
            let history = try readRecords()
            return revision(name, contents: try existing(targetURL(name)), history: history)
        }
    }

    @discardableResult
    func replace(_ name: String, with data: Data) throws -> LocalFileRecord {
        try replaceChecked(name, with: data, expected: nil).record
    }

    /// Compare the opened version under the writer lock and return the committed
    /// version under that same lock. Never silently adopt another editor's write.
    @discardableResult
    func replace(_ name: String, with data: Data, matching expected: LocalFileRevision) throws -> LocalFileRevision {
        try replaceChecked(name, with: data, expected: expected).revision
    }

    private func replaceChecked(_ name: String, with data: Data, expected: LocalFileRevision?) throws -> (record: LocalFileRecord, revision: LocalFileRevision) {
        try OperationGate.shared.run {
            let previous = try readRecords()
            let target = try targetURL(name)
            let original = try existing(target)
            if let expected, expected != revision(name, contents: original, history: previous) {
                throw LocalDraftRevisionError.changed
            }
            guard !previous.contains(where: { $0.state.unfinished }) else { throw FileSafetyError.unfinishedOperation }
            let retainedBytes = try recoveryBytes()
            // Do not write new data over a draft with damaged retained evidence.
            for record in previous { _ = try verifiedSnapshots(record) }
            guard UInt64(data.count) <= maximumFile else { throw FileSafetyError.limitExceeded }
            let bytes = UInt64(data.count + (original?.count ?? 0))
            guard bytes <= maximumRecovery - retainedBytes else { throw FileSafetyError.limitExceeded }
            try capacity(root, bytes * 3 + 64 * 1024)
            // Make the journal's entry durable before publishing an operation.
            try directorySync(root)
            let permissions = original == nil ? nil : (try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions] as? NSNumber)?.intValue
            var record = LocalFileRecord(id: UUID(), createdAt: Date(), target: name,
                                         originalHash: original.map(Self.digest), originalExisted: original != nil,
                                         replacementHash: Self.digest(data),
                                         permissions: permissions, state: .prepared)
            let temporary = journal.appendingPathComponent(".preparing-\(record.id.uuidString)")
            let directory = operationDirectory(record.id)
            try FileSafety.directory(temporary)
            // No target has been touched yet; an interrupted preparation is an inert orphan.
            if let original { try persist(original, at: temporary.appendingPathComponent("original.bin")) }
            try persist(data, at: temporary.appendingPathComponent("replacement.bin"))
            try persist(JSONEncoder().encode(record), at: temporary.appendingPathComponent("record.json"))
            try FileManager.default.moveItem(at: temporary, to: directory)
            // Persist the directory rename before touching the target.
            try directorySync(journal)
            try checkpoint("prepared")
            // Check for external edits after the snapshot, before writing the intent.
            guard try existing(target) == original else { throw FileSafetyError.conflict }
            record.state = .writing
            try saveRecord(record)
            try checkpoint("writing")
            // Recheck after the intent has been persisted too; a writer may have
            // changed the target while the journal write was in progress.
            guard try existing(target) == original else { throw FileSafetyError.conflict }
            try persist(data, at: target, permissions: permissions)
            try checkpoint("replaced")
            guard try existing(target) == data else { throw FileSafetyError.conflict }
            record.state = .committed
            try saveRecord(record)
            return (record, revision(name, contents: data, history: previous + [record]))
        }
    }

    func restore(_ id: UUID, validateSnapshots: (Data?, Data) throws -> Void = { _, _ in }) throws {
        try OperationGate.shared.run {
            let records = try readRecords()
            guard var record = records.first(where: { $0.id == id }) else { throw FileSafetyError.damagedBackup }
            guard record.state != .reverted else { return }
            // Never mutate a target while another unfinished operation exists.
            guard !records.contains(where: { $0.id != id && $0.state.unfinished }) else {
                throw FileSafetyError.unfinishedOperation
            }
            let target = try targetURL(record.target)
            let (original, replacement) = try verifiedSnapshots(record)
            let current = try existing(target)
            // The original means interruption before replacement or after an earlier restore.
            guard current == replacement || current == original else { throw FileSafetyError.conflict }
            // Equal bytes do not prove that the file is still the one originally
            // created by this operation. Do not remove a current draft that may
            // also belong to a different retained, active version.
            if original == nil, current != nil {
                guard !records.contains(where: {
                    $0.id != id && $0.target == record.target && $0.state != .reverted
                }) else { throw FileSafetyError.conflict }
            }
            // A caller may require format/asset integrity in addition to the
            // journal's verified snapshot bytes. Validate before any mutation.
            try validateSnapshots(original, replacement)
            try capacity(root, UInt64(original?.count ?? 0) * 2 + 64 * 1024)
            record.state = .reverting
            try saveRecord(record)
            try checkpoint("reverting")
            // Recheck immediately before the atomic replacement; not a CAS against other processes.
            guard try existing(target) == current else { throw FileSafetyError.conflict }
            if let original {
                try persist(original, at: target, permissions: record.permissions)
            } else {
                if current != nil { try FileManager.default.removeItem(at: target) }
                // On an interrupted deletion retry, sync even if already absent.
                try directorySync(root)
            }
            try checkpoint("restored")
            guard try existing(target) == original else { throw FileSafetyError.conflict }
            record.state = .reverted
            try saveRecord(record)
        }
    }

    /// Retire only terminal records. Unfinished operations prevent rotation entirely.
    func pruneCompleted(keeping count: Int) throws {
        _ = try pruneChecked(keeping: count, expected: nil)
    }

    /// Pruning also changes the opened version. Reject stale pruning and return
    /// the retained version without a separate, racy reread.
    @discardableResult
    func pruneCompleted(keeping count: Int, matching expected: LocalFileRevision) throws -> LocalFileRevision {
        guard let updated = try pruneChecked(keeping: count, expected: expected) else {
            throw FileSafetyError.damagedBackup
        }
        return updated
    }

    private func pruneChecked(keeping count: Int, expected: LocalFileRevision?) throws -> LocalFileRevision? {
        try OperationGate.shared.run {
            guard count >= 1 else { throw FileSafetyError.invalidPath }
            let records = try readRecords()
            if let expected {
                let current = try existing(targetURL(expected.target))
                guard expected == revision(expected.target, contents: current, history: records) else {
                    throw LocalDraftRevisionError.changed
                }
            }
            guard !records.contains(where: { $0.state.unfinished }) else { throw FileSafetyError.unfinishedOperation }
            _ = try recoveryBytes()
            // Retain every record if any snapshot is uncertain; cleanup may not
            // erase the only evidence of a damaged backup.
            for record in records { _ = try verifiedSnapshots(record) }
            for record in records.dropLast(count) {
                let retired = journal.appendingPathComponent(".retired-\(record.id.uuidString)")
                try FileManager.default.moveItem(at: operationDirectory(record.id), to: retired)
                try directorySync(journal)
                try FileManager.default.removeItem(at: retired)
                try directorySync(journal)
            }
            guard let expected else { return nil }
            return revision(expected.target, contents: expected.contents, history: Array(records.suffix(count)))
        }
    }

    func retainedVersions() throws -> [Data] {
        try OperationGate.shared.run {
            let records = try readRecords()
            _ = try recoveryBytes()
            var versions: [Data] = []
            for record in records {
                let (original, replacement) = try verifiedSnapshots(record)
                if let original { versions.append(original) }
                versions.append(replacement)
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
        // Use the descriptor-checked bounded reader for revision bytes and retained snapshots.
        try LocalDraftReader.readBounded(url, limit: Int(maximumFile))
    }

    private func verified(_ url: URL, hash: String) throws -> Data {
        guard let data = try existing(url), Self.digest(data) == hash else { throw FileSafetyError.damagedBackup }
        return data
    }

    private func verifiedSnapshots(_ record: LocalFileRecord) throws -> (Data?, Data) {
        let directory = operationDirectory(record.id)
        let originalURL = directory.appendingPathComponent("original.bin")
        let replacement = try verified(directory.appendingPathComponent("replacement.bin"), hash: record.replacementHash)
        if let hash = record.originalHash {
            return (try verified(originalURL, hash: hash), replacement)
        }
        // A missing hash in old metadata cannot prove that the target never
        // existed. Never authorize deleting a file from such a record.
        guard record.schema == 2, record.originalExisted == false,
              try existing(originalURL) == nil else { throw FileSafetyError.damagedBackup }
        return (nil, replacement)
    }

    private static func validDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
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
        // Atomic replacement is not durable until the containing directory is synchronized.
        try directorySync(url.deletingLastPathComponent())
        guard try existing(url) == data else { throw FileSafetyError.damagedBackup }
    }

    static func synchronizeDirectory(_ url: URL) throws {
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw FileSafetyError.invalidPath }
        defer { _ = close(fd) }
        guard fsync(fd) == 0 else { throw FileSafetyError.damagedBackup }
    }

    private func recoveryBytes() throws -> UInt64 {
        var enumerationFailed = false
        guard let walker = FileManager.default.enumerator(at: journal, includingPropertiesForKeys: nil,
                                                          options: [], errorHandler: { _, _ in
            enumerationFailed = true
            return false
        }) else { throw FileSafetyError.invalidPath }
        var total: UInt64 = 0
        for case let url as URL in walker {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            if attributes[.type] as? FileAttributeType == .typeDirectory { continue }
            let bytes = try FileSafety.regularSize(url, limit: maximumRecovery)
            guard bytes <= maximumRecovery - total else { throw FileSafetyError.limitExceeded }
            total += bytes
        }
        guard !enumerationFailed else { throw FileSafetyError.damagedBackup }
        return total
    }
}
