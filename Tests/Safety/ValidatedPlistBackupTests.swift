import Foundation
import XCTest
@testable import AppSafetyCore

final class ValidatedPlistBackupTests: XCTestCase {
    func testCapturePreservesOriginalAndUnrelatedKeys() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let current = root.appendingPathComponent("live.plist")
        let backup = root.appendingPathComponent("backup.plist")
        let original = try PropertyListSerialization.data(fromPropertyList: ["unrelated": "keep"], format: .binary, options: 0)
        try original.write(to: current)
        let first = try ValidatedPlistBackup.capture(current: current, backup: backup)
        XCTAssertEqual(first.original, original)
        XCTAssertEqual(try ValidatedPlistBackup.dictionary(first.current)["unrelated"] as? String, "keep")
        let changed = try PropertyListSerialization.data(fromPropertyList: ["unrelated": "changed"], format: .xml, options: 0)
        try changed.write(to: current)
        XCTAssertEqual(try ValidatedPlistBackup.capture(current: current, backup: backup).original, original)
    }

    func testMissingAndMalformedCurrentNeverCreateBackup() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let current = root.appendingPathComponent("live")
        let backup = root.appendingPathComponent("backup")
        XCTAssertThrowsError(try ValidatedPlistBackup.capture(current: current, backup: backup))
        for bytes in [Data(), Data("broken".utf8), try PropertyListSerialization.data(fromPropertyList: [1, 2], format: .binary, options: 0)] {
            try bytes.write(to: current)
            XCTAssertThrowsError(try ValidatedPlistBackup.capture(current: current, backup: backup))
            XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
            XCTAssertEqual(try Data(contentsOf: current), bytes)
        }
    }

    func testEmptyOrSymlinkBackupBlocksWithoutOverwriting() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let current = root.appendingPathComponent("live")
        let backup = root.appendingPathComponent("backup")
        let bytes = try PropertyListSerialization.data(fromPropertyList: ["key": 1], format: .binary, options: 0)
        try bytes.write(to: current)
        try Data().write(to: backup)
        XCTAssertThrowsError(try ValidatedPlistBackup.capture(current: current, backup: backup))
        XCTAssertEqual(try Data(contentsOf: backup), Data())
        try FileManager.default.removeItem(at: backup)
        try FileManager.default.createSymbolicLink(at: backup, withDestinationURL: current)
        XCTAssertThrowsError(try ValidatedPlistBackup.capture(current: current, backup: backup))
        XCTAssertEqual(try Data(contentsOf: current), bytes)
    }

    func testISO8601ManifestDateRoundTrips() throws {
        struct Record: Codable { let lastApplied: Date }
        let record = Record(lastApplied: Date(timeIntervalSince1970: 1_700_000_000))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoded = try ValidatedPlistBackup.decodeManifest(Record.self, from: encoder.encode(record))
        XCTAssertEqual(decoded.lastApplied, record.lastApplied)
    }
    func testInspectionDistinguishesAbsenceInvalidAndUnverifiedFormat() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let backup = root.appendingPathComponent("backup")
        XCTAssertEqual(ValidatedPlistBackup.inspect(backup), .missing)
        try Data("invalid".utf8).write(to: backup)
        XCTAssertEqual(ValidatedPlistBackup.inspect(backup), .invalid)
        let bytes = try PropertyListSerialization.data(fromPropertyList: ["key": 1], format: .binary, options: 0)
        try bytes.write(to: backup)
        XCTAssertEqual(ValidatedPlistBackup.inspect(backup), .unverifiedDictionary)
        XCTAssertEqual(try ValidatedPlistBackup.read(backup), bytes)
        XCTAssertFalse(DisplayChangeAdmission.isAvailable)
    }

    func testOversizedOrLinkedBackupIsNotExportable() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let large = root.appendingPathComponent("large")
        try Data(repeating: 0, count: ValidatedPlistBackup.maximumBytes + 1).write(to: large)
        XCTAssertThrowsError(try ValidatedPlistBackup.read(large))
        XCTAssertEqual(ValidatedPlistBackup.inspect(large), .invalid)
        let linked = root.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: large)
        XCTAssertThrowsError(try ValidatedPlistBackup.read(linked))
        XCTAssertEqual(ValidatedPlistBackup.inspect(linked), .invalid)
    }
}
