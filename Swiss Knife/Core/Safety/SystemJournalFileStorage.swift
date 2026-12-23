import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Dedicated service-owned metadata root, NOT the wallpaper draft directory.
/// The caller must provision a trusted parent and restrict access to participating
/// processes. No storage primitive here grants privileged access or starts a service.
nonisolated final class SystemJournalFileStorage: SystemJournalStorage {
    private let directoryFD: Int32
    private let processLock = NSLock()
    private let checkpoint: (String) throws -> Void
    private let capacity: (Int32, UInt64) throws -> Void

    private init(directory: URL, checkpoint: @escaping (String) throws -> Void = { _ in },
                 capacity: @escaping (Int32, UInt64) throws -> Void = SystemJournalFileStorage.checkCapacity) throws {
        guard directory.isFileURL else { throw SystemJournalError.storageFailure }
        self.checkpoint = checkpoint
        self.capacity = capacity
        directoryFD = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directoryFD >= 0 else { throw SystemJournalError.storageFailure }
    }

    deinit { _ = close(directoryFD) }

    /// Existing roots are never initialized or reset, even if their journal is absent.
    /// A provisioning failure leaves the directory and all evidence for diagnosis.
    static func provision(directory: URL) throws -> SystemJournalFileStorage {
        guard directory.isFileURL, mkdir(directory.path, 0o700) == 0 else {
            throw SystemJournalError.storageFailure
        }
        let storage = try SystemJournalFileStorage(directory: directory)
        // Only provisioning can create the lock. Recreating a lost lock while another
        // process holds its old inode would silently break serialization.
        let lock = openat(storage.directoryFD, "journal.lock", O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw SystemJournalError.storageFailure }
        defer { _ = close(lock) }
        guard fsync(lock) == 0, fsync(storage.directoryFD) == 0 else { throw SystemJournalError.storageFailure }
        try storage.withExclusiveLock {
            try storage.writeDurably(Data("{\"schema\":1,\"records\":[]}".utf8))
        }
        // Make the newly created root durable in its already trusted parent as well.
        let parent = open(directory.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard parent >= 0 else { throw SystemJournalError.storageFailure }
        defer { _ = close(parent) }
        guard fsync(parent) == 0 else { throw SystemJournalError.storageFailure }
        return storage
    }

    static func openExisting(directory: URL, checkpoint: @escaping (String) throws -> Void = { _ in },
                             capacity: @escaping (Int32, UInt64) throws -> Void = SystemJournalFileStorage.checkCapacity) throws -> SystemJournalFileStorage {
        let storage = try SystemJournalFileStorage(directory: directory, checkpoint: checkpoint, capacity: capacity)
        // A missing, malformed or unsupported record is never interpreted as an empty root.
        _ = try SystemOperationJournal(storage: storage).records()
        return storage
    }

    func withExclusiveLock<T>(_ body: () throws -> T) throws -> T {
        guard processLock.try() else { throw SystemJournalError.busy }
        defer { processLock.unlock() }
        let fd = openat(directoryFD, "journal.lock", O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw SystemJournalError.storageFailure }
        defer { _ = close(fd) }
        var attributes = stat()
        guard fstat(fd, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG,
              attributes.st_nlink == 1 else { throw SystemJournalError.storageFailure }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw SystemJournalError.busy }
        defer { _ = flock(fd, LOCK_UN) }
        // A failed durable write has an uncertain outcome. Preserve it for inspection
        // and block every participant, even after this process has exited.
        var marker = stat()
        guard fstatat(directoryFD, "journal.uncertain", &marker, AT_SYMLINK_NOFOLLOW) != 0,
              errno == ENOENT else { throw SystemJournalError.storageFailure }
        return try body()
    }

    func read() throws -> Data? {
        let fd = openat(directoryFD, "journal.json", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw SystemJournalError.storageFailure }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var attributes = stat()
        guard fstat(fd, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG,
              attributes.st_nlink == 1, attributes.st_size >= 0,
              attributes.st_size <= SystemOperationJournal.maximumBytes else {
            throw SystemJournalError.invalidJournal
        }
        var bytes = Data()
        while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            guard bytes.count + chunk.count <= SystemOperationJournal.maximumBytes else {
                throw SystemJournalError.invalidJournal
            }
            bytes.append(chunk)
        }
        return bytes
    }

    func writeDurably(_ data: Data) throws {
        guard data.count <= SystemOperationJournal.maximumBytes else { throw SystemJournalError.capacityExceeded }
        try capacity(directoryFD, UInt64(data.count) + 64 * 1024 * 1024)
        let markerFD = openat(directoryFD, "journal.uncertain", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard markerFD >= 0 else { throw SystemJournalError.storageFailure }
        defer { _ = close(markerFD) }
        guard fsync(markerFD) == 0, fsync(directoryFD) == 0 else { throw SystemJournalError.storageFailure }
        try checkpoint("intentPersisted")
        let name = ".pending-\(UUID().uuidString)"
        let fd = openat(directoryFD, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw SystemJournalError.storageFailure }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        // Failed temporary files are deliberately retained. Never fall back to truncation.
        try handle.write(contentsOf: data)
        try handle.synchronize()
        try checkpoint("snapshotWritten")
        guard renameat(directoryFD, name, directoryFD, "journal.json") == 0,
              fsync(directoryFD) == 0 else { throw SystemJournalError.storageFailure }
        try checkpoint("journalReplaced")
        guard try read() == data else { throw SystemJournalError.storageFailure }
        try checkpoint("journalVerified")
        guard unlinkat(directoryFD, "journal.uncertain", 0) == 0,
              fsync(directoryFD) == 0 else { throw SystemJournalError.storageFailure }
    }

    static func checkCapacity(_ directoryFD: Int32, required: UInt64) throws {
        var volume = statvfs()
        guard fstatvfs(directoryFD, &volume) == 0, volume.f_frsize > 0,
              UInt64(volume.f_bavail) >= required / UInt64(volume.f_frsize) + 1 else {
            throw FileSafetyError.insufficientSpace
        }
    }
}
