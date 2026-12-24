import Foundation

nonisolated struct PreviewSample: Codable, Equatable, Sendable {
    let width: Int
    let height: Int
    let asset: UUID
}

nonisolated enum HarnessFailure: Error, LocalizedError {
    case check(String)
    var errorDescription: String? {
        switch self { case .check(let message): return message }
    }
}

/// A deliberately app-local harness. Its only inputs are fixed synthetic bytes
/// and bounded preview numbers; no user-supplied paths or external data.
nonisolated final class SyntheticHarness {
    private let root: URL
    private let assetID = UUID(uuidString: "D7F9B6AA-21BF-42E8-8589-ED72D0C27E6A")!
    private let fixture = Data("SAFE-PREVIEW-SYNTHETIC-ASSET".utf8)
    private var draft: URL { root.appendingPathComponent("SyntheticDraft", isDirectory: true) }

    init(root: URL) throws {
        self.root = root
        try FileSafety.directory(root)
    }

    private func transactions(_ directory: URL) -> LocalFileTransactions {
        LocalFileTransactions(root: directory, allowed: ["project.json"])
    }

    private func sample(width: Int = 390, height: Int = 844) -> PreviewSample {
        PreviewSample(width: width, height: height, asset: assetID)
    }

    private func metadata(_ directory: URL) -> URL {
        directory.appendingPathComponent("project.json")
    }

    private func asset(_ directory: URL) -> URL {
        directory.appendingPathComponent("\(assetID.uuidString).image")
    }

    private func require(_ condition: Bool, _ message: String) throws {
        guard condition else { throw HarnessFailure.check(message) }
    }

    private func read(_ directory: URL, reader: inout LocalDraftReader) throws -> PreviewSample? {
        let records = try transactions(directory).records()
        guard !records.contains(where: { $0.state.unfinished }) else {
            throw FileSafetyError.unfinishedOperation
        }
        let allowMissing = records.allSatisfy { $0.state == .reverted }
        let result: (PreviewSample, [UUID: Data])? = try reader.load(
            root: directory, allowMissingProject: allowMissing,
            decodeDocument: { data in
                let decoded = try JSONDecoder().decode(PreviewSample.self, from: data)
                guard (240...1024).contains(decoded.width), (320...1366).contains(decoded.height),
                      decoded.asset == self.assetID else { throw FileSafetyError.invalidFile }
                return decoded
            },
            assetIDs: { [$0.asset] },
            decodeAsset: { id, data in
                guard id == self.assetID, data == self.fixture else { throw FileSafetyError.invalidFile }
                return data
            }
        )
        return result?.0
    }

    private func writeFixture(_ directory: URL) throws {
        try FileSafety.directory(directory)
        let file = asset(directory)
        if let existing = try LocalDraftReader.readBounded(file, limit: 128) {
            try require(existing == fixture, "Existing synthetic asset was not overwritten.")
        } else {
            try fixture.write(to: file, options: .withoutOverwriting)
        }
    }

    func createOrReopen() throws -> PreviewSample {
        var reader = LocalDraftReader()
        if let existing = try read(draft, reader: &reader) { return existing }
        try require(reader.loadVerified, "Draft load was not verified.")
        try writeFixture(draft)
        let value = sample()
        _ = try transactions(draft).replace("project.json", with: JSONEncoder().encode(value))
        return try reopen()
    }

    func reopen() throws -> PreviewSample {
        var reader = LocalDraftReader()
        guard let value = try read(draft, reader: &reader), reader.loadVerified else {
            throw HarnessFailure.check("No verified synthetic sample.")
        }
        return value
    }

    func save(width: Int, height: Int) throws -> PreviewSample {
        guard (240...1024).contains(width), (320...1366).contains(height) else {
            throw FileSafetyError.invalidFile
        }
        // Never save over an unverified local sample.
        _ = try reopen()
        let value = sample(width: width, height: height)
        let store = transactions(draft)
        _ = try store.replace("project.json", with: JSONEncoder().encode(value))
        // Retain a bounded history for repeated safe UI use.
        try store.pruneCompleted(keeping: 10)
        return try reopen()
    }

    private func withSyntheticCase<T>(_ body: (URL) throws -> T) throws -> T {
        let cases = root.appendingPathComponent("SyntheticCases", isDirectory: true)
        try FileSafety.directory(cases)
        let directory = cases.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileSafety.directory(directory)
        // The only removed path is the unique test case created above.
        defer { try? FileManager.default.removeItem(at: directory) }
        return try body(directory)
    }

    private func populated(_ directory: URL) throws -> Data {
        try writeFixture(directory)
        let original = try JSONEncoder().encode(sample())
        _ = try transactions(directory).replace("project.json", with: original)
        return original
    }

    func testInsufficientSpace() throws -> String {
        try withSyntheticCase { directory in
            let original = try populated(directory)
            let failing = LocalFileTransactions(root: directory, allowed: ["project.json"], capacity: { _, _ in
                throw FileSafetyError.insufficientSpace
            })
            var blocked = false
            do {
                _ = try failing.replace("project.json", with: JSONEncoder().encode(sample(width: 420)))
            } catch FileSafetyError.insufficientSpace { blocked = true }
            try require(blocked, "Expected artificial storage limit to reject the save.")
            try require(try Data(contentsOf: metadata(directory)) == original, "Original synthetic draft changed.")
            try require(try transactions(directory).records().count == 1, "Unexpected journal record.")
            return "PASS: artificial disk-space failure left the original and journal intact."
        }
    }

    func testInterruptedSave() throws -> String {
        try withSyntheticCase { directory in
            let original = try populated(directory)
            let failing = LocalFileTransactions(root: directory, allowed: ["project.json"], checkpoint: { checkpoint in
                if checkpoint == "replaced" { throw CocoaError(.userCancelled) }
            })
            var interrupted = false
            do {
                _ = try failing.replace("project.json", with: JSONEncoder().encode(sample(width: 420)))
            } catch { interrupted = true }
            try require(interrupted, "Expected injected interruption.")
            let reopened = transactions(directory)
            guard let pending = try reopened.records().first(where: { $0.state.unfinished }) else {
                throw HarnessFailure.check("No unfinished operation was recorded.")
            }
            try reopened.restore(pending.id)
            try require(try Data(contentsOf: metadata(directory)) == original, "Rollback did not restore original bytes.")
            try reopened.restore(pending.id)
            try require(try Data(contentsOf: metadata(directory)) == original, "Repeated rollback changed the draft.")
            return "PASS: simulated interrupted save was resolved by reopening and repeating local recovery."
        }
    }

    func testDamagedAsset() throws -> String {
        try withSyntheticCase { directory in
            let original = try populated(directory)
            let damaged = Data("INVALID TEST FIXTURE".utf8)
            try damaged.write(to: asset(directory), options: .atomic)
            var reader = LocalDraftReader()
            var blocked = false
            do { _ = try read(directory, reader: &reader) } catch { blocked = true }
            try require(blocked && !reader.loadVerified, "Expected damaged image to block local loading.")
            try require(try Data(contentsOf: metadata(directory)) == original, "Project was overwritten.")
            try require(try Data(contentsOf: asset(directory)) == damaged, "Damaged fixture was overwritten.")
            return "PASS: damaged synthetic data blocked loading; autosave gate remained closed."
        }
    }

    func testMissingAsset() throws -> String {
        try withSyntheticCase { directory in
            let original = try populated(directory)
            try FileManager.default.removeItem(at: asset(directory))
            var reader = LocalDraftReader()
            var blocked = false
            do { _ = try read(directory, reader: &reader) } catch { blocked = true }
            try require(blocked && !reader.loadVerified, "Expected missing image to block local loading.")
            try require(try Data(contentsOf: metadata(directory)) == original, "Project was overwritten.")
            return "PASS: missing synthetic image blocked loading without replacing the project."
        }
    }

    func testReadbackFailure() throws -> String {
        var bytes: Data?
        var refuseRead = false
        let store = try LaunchSafetyStore(read: {
            if refuseRead { throw CocoaError(.fileReadUnknown) }
            return bytes
        }, write: { data in
            bytes = data
            refuseRead = true
        })
        var blocked = false
        do { try store.beginSession() } catch { blocked = true }
        try require(blocked && store.record.phase == .idle, "Failed readback advanced in-memory state.")
        refuseRead = false
        let reopened = try LaunchSafetyStore(read: { bytes }, write: { bytes = $0 })
        try require(reopened.record.needsRecovery && reopened.record.phase == .starting,
                    "Reopened journal lost interrupted marker.")
        return "PASS: artificial readback failure left the session unresolved for recovery."
    }

    func testLocalStartupJournal() throws -> String {
        try withSyntheticCase { directory in
            let journal = directory.appendingPathComponent("startup.json")
            let store = try LaunchSafetyStore(fileURL: journal)
            try store.beginSession()
            let reopened = try LaunchSafetyStore(fileURL: journal)
            try require(reopened.record.needsRecovery, "Interrupted startup was not detected.")
            try reopened.confirmStartup()
            try reopened.enterBackground()
            let clean = try LaunchSafetyStore(fileURL: journal)
            try require(!clean.record.needsRecovery, "Clean background session was misclassified.")
            return "PASS: local startup journal detected unfinished launch and clean background state."
        }
    }
}
