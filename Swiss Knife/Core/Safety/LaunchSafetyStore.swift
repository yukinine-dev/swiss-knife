import Foundation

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
    case invalidJournal, unsupportedVersion, verificationFailed

    var errorDescription: String? {
        switch self {
        case .invalidJournal: return "The startup journal is invalid. The original has been preserved."
        case .unsupportedVersion: return "This startup journal was written by an unsupported version."
        case .verificationFailed: return "The startup journal could not be saved and verified."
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

    init(read: @escaping Reader, write: @escaping Writer) throws {
        self.read = read
        self.write = write
        if let data = try read() {
            self.record = try Self.decode(data)
        } else {
            self.record = LaunchSafetyRecord()
        }
    }

    convenience init(fileURL: URL) throws {
        try self.init(read: { try Self.readFile(fileURL) }, write: { data in
            try Self.ensureDirectory(fileURL.deletingLastPathComponent())
            // Same-directory atomic replacement. Never use UserDefaults as a write-ahead journal.
            try data.write(to: fileURL, options: .atomic)
            let handle = try FileHandle(forWritingTo: fileURL)
            defer { try? handle.close() }
            try handle.synchronize()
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
        try write(data)
        guard let saved = try read(), saved == data else {
            throw LaunchSafetyError.verificationFailed
        }
        // Do not advance in-memory state when the durable write or readback failed.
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
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = attributes[.size] as? NSNumber, size.intValue <= 64 * 1024 else {
                throw LaunchSafetyError.invalidJournal
            }
            return try Data(contentsOf: url)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
            (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) {
            return nil
        }
    }

    private static func ensureDirectory(_ directory: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let attributes = try fm.attributesOfItem(atPath: directory.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else {
            throw LaunchSafetyError.invalidJournal
        }
    }

    /// Explicit user action only; preserves the old bytes before replacing the journal.
    /// Does not reset preferences, delete backups, or claim to undo system changes.
    static func archiveAndReset(fileURL: URL) throws -> LaunchSafetyStore {
        let fm = FileManager.default
        try ensureDirectory(fileURL.deletingLastPathComponent())
        if fm.fileExists(atPath: fileURL.path) {
            let attributes = try fm.attributesOfItem(atPath: fileURL.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = attributes[.size] as? NSNumber, size.intValue <= 1024 * 1024 else {
                throw LaunchSafetyError.invalidJournal
            }
            let archive = fileURL.deletingLastPathComponent()
                .appendingPathComponent("startup-\(UUID().uuidString).previous.json")
            // Copy first: failure leaves the live journal untouched.
            try fm.copyItem(at: fileURL, to: archive)
        }
        var reset = LaunchSafetyRecord()
        reset.recoveryRequested = true
        let data = try JSONEncoder().encode(reset)
        try data.write(to: fileURL, options: .atomic)
        guard try readFile(fileURL) == data else { throw LaunchSafetyError.verificationFailed }
        return try LaunchSafetyStore(fileURL: fileURL)
    }
}
