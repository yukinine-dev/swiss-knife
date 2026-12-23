import Foundation

/// Conservative backup handling: absence is an error, never permission to delete.
nonisolated enum ValidatedPlistBackup {
    enum Failure: Error { case notDictionary, verificationFailed }

    static func dictionary(_ data: Data) throws -> [String: Any] {
        let value = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        guard let dictionary = value as? [String: Any] else { throw Failure.notDictionary }
        return dictionary
    }

    static func read(_ url: URL) throws -> Data {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw Failure.notDictionary
        }
        let data = try Data(contentsOf: url)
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
