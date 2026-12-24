import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// App-local diagnostics only. A healthy app launch says nothing about system tweaks.
nonisolated struct LaunchSafetyRecord: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Sendable {
        case idle, starting, foreground, background
    }

    var schemaVersion = 1
    var sessionID: UUID?
    var phase: Phase = .idle
    var updatedAt = Date()
    var recoveryRequested = false

    var needsRecovery: Bool {
        recoveryRequested || phase == .starting || phase == .foreground
    }
}

nonisolated enum LaunchSafetyError: Error, LocalizedError {
    case invalidJournal, unsupportedVersion, verificationFailed, changedJournal

    var errorDescription: String? {
        switch self {
        case .invalidJournal: return "The startup journal is invalid. The original has been preserved."
        case .unsupportedVersion: return "This startup journal was written by an unsupported version."
        case .verificationFailed: return "The startup journal could not be saved and verified."
        case .changedJournal: return "The startup journal changed since it was opened. The current record has been preserved."
        }
    }
}

/// The UI owns this store on the main actor. Tests can inject failing storage.
nonisolated final class LaunchSafetyStore {
    typealias Reader = () throws -> Data?
    typealias Writer = (Data) throws -> Void

    private let read: Reader
    private let write: Writer
    private(set) var record: LaunchSafetyRecord
    private var persistedBytes: Data?

    init(read: @escaping Reader, write: @escaping Writer) throws {
        self.read = read
        self.write = write
        let previous = try read()
        self.persistedBytes = previous
        if let data = previous {
            self.record = try Self.decode(data)
        } else {
            self.record = LaunchSafetyRecord()
        }
    }

    convenience init(fileURL: URL) throws {
        try self.init(read: { try Self.readFile(fileURL) }, write: { data in
            try Self.ensureDirectory(fileURL.deletingLastPathComponent())
            // Same-directory atomic replacement. Never use UserDefaults as a write-ahead journal.
            try Self.replaceJournal(data, at: fileURL)
        })
    }

    func beginSession() throws {
        var next = record
        next.sessionID = UUID()
        next.phase = .starting
        next.recoveryRequested = false
        try commit(next)
    }

    func confirmStartup() throws {
        guard record.phase == .starting else { return }
        var next = record
        next.phase = .foreground
        try commit(next)
    }

    func enterBackground() throws {
        // A launch interrupted before validation remains unresolved.
        guard record.phase == .foreground else { return }
        var next = record
        next.phase = .background
        try commit(next)
    }

    func enterForeground() throws {
        guard record.phase == .background else { return }
        var next = record
        next.phase = .foreground
        try commit(next)
    }

    func requestRecovery() throws {
        var next = record
        next.recoveryRequested = true
        try commit(next)
    }

    private func commit(_ candidate: LaunchSafetyRecord) throws {
        var next = candidate
        next.updatedAt = Date()
        let data = try JSONEncoder().encode(next)
        // A stale store must not overwrite a newer or damaged on-disk journal.
        guard try read() == persistedBytes else { throw LaunchSafetyError.changedJournal }
        try write(data)
        guard let saved = try read(), saved == data else {
            throw LaunchSafetyError.verificationFailed
        }
        // Do not advance in-memory state when the durable write or readback failed.
        persistedBytes = data
        record = next
    }

    static func decode(_ data: Data) throws -> LaunchSafetyRecord {
        guard data.count <= 64 * 1024,
              let record = try? JSONDecoder().decode(LaunchSafetyRecord.self, from: data) else {
            throw LaunchSafetyError.invalidJournal
        }
        guard record.schemaVersion == 1 else { throw LaunchSafetyError.unsupportedVersion }
        guard record.phase == .idle || record.sessionID != nil else {
            throw LaunchSafetyError.invalidJournal
        }
        return record
    }

    static func readFile(_ url: URL) throws -> Data? {
        try readBoundedFile(url, limit: 64 * 1024)
    }

    /// Check the opened file and limit actual bytes, not just path attributes.
    /// A dangling symlink or a named pipe is not a missing startup journal.
    private static func readBoundedFile(_ url: URL, limit: Int) throws -> Data? {
        guard url.isFileURL else { throw LaunchSafetyError.invalidJournal }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw LaunchSafetyError.invalidJournal }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var original = stat()
        guard fstat(fd, &original) == 0, original.st_mode & S_IFMT == S_IFREG,
              original.st_nlink == 1, original.st_size >= 0,
              original.st_size <= Int64(limit) else {
            throw LaunchSafetyError.invalidJournal
        }
        var data = Data()
        while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            guard chunk.count <= limit - data.count else { throw LaunchSafetyError.invalidJournal }
            data.append(chunk)
        }
        var final = stat(), path = stat()
        guard data.count == Int(original.st_size), fstat(fd, &final) == 0,
              lstat(url.path, &path) == 0,
              sameSnapshot(original, final), sameSnapshot(original, path) else {
            throw LaunchSafetyError.changedJournal
        }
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

    private static func ensureDirectory(_ directory: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let attributes = try fm.attributesOfItem(atPath: directory.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else {
            throw LaunchSafetyError.invalidJournal
        }
    }

    private static func synchronizeDirectory(_ directory: URL) throws {
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw LaunchSafetyError.verificationFailed }
        defer { _ = close(fd) }
        guard fsync(fd) == 0 else { throw LaunchSafetyError.verificationFailed }
    }

    private static func replaceJournal(_ data: Data, at fileURL: URL) throws {
        try data.write(to: fileURL, options: .atomic)
        let fd = open(fileURL.path, O_WRONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw LaunchSafetyError.verificationFailed }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var attributes = stat()
        guard fstat(fd, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG,
              attributes.st_nlink == 1 else { throw LaunchSafetyError.verificationFailed }
        try handle.synchronize()
        try synchronizeDirectory(fileURL.deletingLastPathComponent())
        guard try readFile(fileURL) == data else { throw LaunchSafetyError.verificationFailed }
    }

    /// Explicit user action only; preserves the old bytes before replacing the journal.
    /// Does not reset preferences, delete backups, or claim to undo system changes.
    static func archiveAndReset(fileURL: URL, checkpoint: (URL) throws -> Void = { _ in }) throws -> LaunchSafetyStore {
        let fm = FileManager.default
        let parent = fileURL.deletingLastPathComponent()
        try ensureDirectory(parent)
        let archiveLimit = 1024 * 1024
        let original = try readBoundedFile(fileURL, limit: archiveLimit)
        if let original {
            let id = UUID().uuidString
            let staging = parent.appendingPathComponent(".startup-\(id).partial")
            let archive = parent.appendingPathComponent("startup-\(id).previous.json")
            // Exclusive private staging file; never truncate an existing path.
            let fd = open(staging.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw LaunchSafetyError.verificationFailed }
            defer { try? fm.removeItem(at: staging) }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            try handle.write(contentsOf: original)
            try handle.synchronize()
            try handle.close()
            try checkpoint(staging)
            guard try readBoundedFile(staging, limit: archiveLimit) == original,
                  try readBoundedFile(fileURL, limit: archiveLimit) == original else {
                throw LaunchSafetyError.verificationFailed
            }
            // Publish only the verified backup; sync its directory before reset.
            try fm.moveItem(at: staging, to: archive)
            try synchronizeDirectory(parent)
            guard try readBoundedFile(archive, limit: archiveLimit) == original else {
                throw LaunchSafetyError.verificationFailed
            }
        }
        guard try readBoundedFile(fileURL, limit: archiveLimit) == original else {
            throw LaunchSafetyError.changedJournal
        }
        var reset = LaunchSafetyRecord()
        reset.recoveryRequested = true
        let data = try JSONEncoder().encode(reset)
        try replaceJournal(data, at: fileURL)
        return try LaunchSafetyStore(fileURL: fileURL)
    }
}
