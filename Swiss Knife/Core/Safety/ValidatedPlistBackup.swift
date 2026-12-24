import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Conservative backup handling: absence is an error, never permission to delete.
nonisolated enum ValidatedPlistBackup {
    enum Failure: Error { case notDictionary, verificationFailed, readFailed, sizeLimit }
    enum Inspection: Equatable { case missing, invalid, unverifiedDictionary }
    static let maximumBytes = 1024 * 1024

    static func dictionary(_ data: Data) throws -> [String: Any] {
        guard !data.isEmpty, data.count <= maximumBytes else { throw Failure.sizeLimit }
        let value = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        guard let dictionary = value as? [String: Any] else { throw Failure.notDictionary }
        return dictionary
    }

    /// A valid dictionary is evidence of format only, never permission to restore.
    static func inspect(_ url: URL) -> Inspection {
        guard url.isFileURL else { return .invalid }
        var attributes = stat()
        if lstat(url.path, &attributes) != 0 {
            return errno == ENOENT ? .missing : .invalid
        }
        return (try? read(url)) == nil ? .invalid : .unverifiedDictionary
    }

    /// Bounded read of local data without following a final symlink or blocking
    /// on a substituted FIFO. No system restoration is implemented here.
    static func read(_ url: URL) throws -> Data {
        guard url.isFileURL else { throw Failure.readFailed }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw Failure.readFailed }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? input.close() }
        var attributes = stat()
        guard fstat(fd, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG,
              attributes.st_size > 0 else { throw Failure.notDictionary }
        guard attributes.st_size <= Int64(maximumBytes) else { throw Failure.sizeLimit }
        let expected = Int(attributes.st_size)
        var data = Data()
        while let chunk = try input.read(upToCount: 64 * 1024), !chunk.isEmpty {
            guard chunk.count <= expected - data.count else { throw Failure.verificationFailed }
            data.append(chunk)
        }
        guard data.count == expected else { throw Failure.verificationFailed }
        _ = try dictionary(data)
        return data
    }

    /// Existing backups must validate; they are never overwritten on failure.
    static func capture(current: URL, backup: URL) throws -> (current: Data, original: Data) {
        let currentData = try read(current)
        // Unlike fileExists, attributes distinguish missing from inaccessible.
        do {
            _ = try FileManager.default.attributesOfItem(atPath: backup.path)
            return (currentData, try read(backup))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // Only confirmed absence permits creating a backup.
        }
        try FileManager.default.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: true)
        try currentData.write(to: backup, options: .atomic)
        let handle = try FileHandle(forWritingTo: backup)
        defer { try? handle.close() }
        try handle.synchronize()
        guard try read(backup) == currentData else { throw Failure.verificationFailed }
        return (currentData, currentData)
    }

    static func decodeManifest<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }
}
