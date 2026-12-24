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
    // Two valid 1x1 RGB PNGs of exactly 72 bytes: red and blue.
    private let fixture = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAAD0lEQVR4AQEEAPv/AP8AAAMBAQCNHeWCAAAAAElFTkSuQmCC")!
    private let substitutedFixture = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAAD0lEQVR4AQEEAPv/AAAA/wEDAQB8wnTbAAAAAElFTkSuQmCC")!
    // V1's old synthetic sample is left untouched; no silent migration.
    private var draft: URL { root.appendingPathComponent("SyntheticDraftV2", isDirectory: true) }
    private var openedRevision: LocalFileRevision?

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

    private func encode(_ value: PreviewSample) throws -> Data {
        try LocalDraftReader.encode(value, assetIDs: { [$0.asset] }, images: [assetID: fixture])
    }

    private func validate(_ value: PreviewSample) throws {
        guard (240...1024).contains(value.width), (320...1366).contains(value.height),
              value.asset == assetID else { throw FileSafetyError.invalidFile }
    }

    // Only call under the composite app-local gate in actual editor operations.
    private func read(_ directory: URL, reader: inout LocalDraftReader) throws -> (PreviewSample?, LocalFileRevision) {
        let store = transactions(directory)
        let before = try store.currentRevision("project.json")
        guard !before.hasUnfinishedOperation else { throw FileSafetyError.unfinishedOperation }
        let manifests = try LocalDraftReader.combinedDigests(
            try store.retainedVersions() + [before.projectBytes].compactMap { $0 },
            as: PreviewSample.self, assetIDs: { [$0.asset] }, validateDocument: validate)
        try LocalDraftReader.verifyAssets(manifests, root: directory)
        let orphan = !before.hasHistory && FileManager.default.fileExists(atPath: asset(directory).path)
        let result: (PreviewSample, [UUID: Data])? = try reader.load(
            root: directory, allowMissingProject: !before.hasActiveHistory && !orphan,
            documentType: PreviewSample.self, assetIDs: { [$0.asset] }, validateDocument: validate,
            decodeAsset: { id, data in
                // The core verified the manifest SHA-256 before this callback.
                guard id == self.assetID else { throw FileSafetyError.invalidFile }
                return data
            }
        )
        let after = try store.currentRevision("project.json")
        guard before == after, reader.loadVerified, reader.verifiedProjectBytes == after.projectBytes else {
            reader = LocalDraftReader()
            throw LocalDraftRevisionError.changed
        }
        return (result?.0, after)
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

    private func verifyCandidate(_ bytes: Data, in directory: URL) throws {
        let manifest = try LocalDraftReader.manifest(bytes, as: PreviewSample.self,
            assetIDs: { [$0.asset] }, validateDocument: validate)
        try LocalDraftReader.verifyAssets(manifest.digests, root: directory)
    }

    func createOrReopen() throws -> PreviewSample {
        openedRevision = nil
        return try OperationGate.draftEditor.run {
            var reader = LocalDraftReader()
            let (existing, before) = try read(draft, reader: &reader)
            if let existing {
                openedRevision = before
                return existing
            }
            try require(reader.loadVerified, "Draft load was not verified.")
            try writeFixture(draft)
            let bytes = try encode(sample())
            try verifyCandidate(bytes, in: draft)
            let committed = try transactions(draft).replace("project.json", with: bytes, matching: before)
            let (value, after) = try read(draft, reader: &reader)
            guard let value, after == committed else { throw LocalDraftRevisionError.changed }
            openedRevision = after
            return value
        }
    }

    func reopen() throws -> PreviewSample {
        openedRevision = nil
        return try OperationGate.draftEditor.run {
            var reader = LocalDraftReader()
            let (value, revision) = try read(draft, reader: &reader)
            guard let value, reader.loadVerified else {
                throw HarnessFailure.check("No verified synthetic sample.")
            }
            openedRevision = revision
            return value
        }
    }

    func save(width: Int, height: Int) throws -> PreviewSample {
        guard (240...1024).contains(width), (320...1366).contains(height) else {
            throw FileSafetyError.invalidFile
        }
        guard let expected = openedRevision else {
            throw HarnessFailure.check("Save is blocked until an explicit verified reopen.")
        }
        do {
            return try OperationGate.draftEditor.run {
                let store = transactions(draft)
                guard try store.currentRevision("project.json") == expected else {
                    throw LocalDraftRevisionError.changed
                }
                var reader = LocalDraftReader()
                let (opened, actual) = try read(draft, reader: &reader)
                guard opened != nil, actual == expected else { throw LocalDraftRevisionError.changed }
                let candidate = try encode(sample(width: width, height: height))
                // Preflight old/current digests above and candidate digest below.
                try verifyCandidate(candidate, in: draft)
                let committed = try store.replace("project.json", with: candidate, matching: expected)
                let pruned = try store.pruneCompleted(keeping: 10, matching: committed)
                let (value, after) = try read(draft, reader: &reader)
                guard let value, after == pruned else { throw LocalDraftRevisionError.changed }
                openedRevision = after
                return value
            }
        } catch {
            openedRevision = nil
            throw error
        }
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
        let original = try encode(sample())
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
                _ = try failing.replace("project.json", with: encode(sample(width: 420)))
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
                _ = try failing.replace("project.json", with: encode(sample(width: 420)))
            } catch { interrupted = true }
            try require(interrupted, "Expected injected interruption.")
            let reopened = transactions(directory)
            guard let pending = try reopened.records().first(where: { $0.state.unfinished }) else {
                throw HarnessFailure.check("No unfinished operation was recorded.")
            }
            func verify(_ prior: Data?, _ replacement: Data) throws {
                let digests = try LocalDraftReader.combinedDigests([prior, replacement].compactMap { $0 },
                    as: PreviewSample.self, assetIDs: { [$0.asset] }, validateDocument: validate)
                try LocalDraftReader.verifyAssets(digests, root: directory)
            }
            try reopened.restore(pending.id, validateSnapshots: verify)
            try require(try Data(contentsOf: metadata(directory)) == original, "Rollback did not restore original bytes.")
            try reopened.restore(pending.id, validateSnapshots: verify)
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

    func testStaleEditor() throws -> String {
        try withSyntheticCase { directory in
            let first = try SyntheticHarness(root: directory)
            let second = try SyntheticHarness(root: directory)
            _ = try first.createOrReopen()
            _ = try second.createOrReopen()
            let latest = try second.save(width: 420, height: 900)
            let store = transactions(second.draft)
            let latestRevision = try store.currentRevision("project.json")
            var rejected = false
            do { _ = try first.save(width: 480, height: 950) }
            catch LocalDraftRevisionError.changed { rejected = true }
            try require(rejected, "Stale editor was not rejected by the version check.")
            var blocked = false
            do { _ = try first.save(width: 500, height: 960) }
            catch { blocked = true }
            try require(blocked, "Stale editor retained write permission.")
            try require(try store.currentRevision("project.json") == latestRevision, "Newer bytes or journal were changed.")
            try require(try second.reopen() == latest, "Latest synthetic sample was not preserved.")
            return "PASS: stale editor save rejected; latest draft (420 × 900) and journal preserved."
        }
    }

    func testSameSizeImageSubstitution() throws -> String {
        try withSyntheticCase { directory in
            let local = try SyntheticHarness(root: directory)
            _ = try local.createOrReopen()
            let store = transactions(local.draft)
            let revision = try store.currentRevision("project.json")
            try require(fixture.count == substitutedFixture.count && fixture != substitutedFixture,
                        "Expected two distinct PNG fixtures of the same size.")
            try substitutedFixture.write(to: asset(local.draft), options: .atomic)
            var reader = LocalDraftReader()
            var decoded = false
            var mismatch = false
            do {
                let _: (PreviewSample, [UUID: Data])? = try reader.load(
                    root: local.draft, allowMissingProject: false, documentType: PreviewSample.self,
                    assetIDs: { [$0.asset] }, validateDocument: validate,
                    decodeAsset: { _, data in decoded = true; return data })
            } catch LocalDraftReadError.checksumMismatch { mismatch = true }
            try require(mismatch && !decoded && !reader.loadVerified,
                        "SHA-256 must reject the other valid PNG before the decoder.")
            var rejectedSave = false
            do { _ = try local.save(width: 420, height: 900) }
            catch LocalDraftReadError.checksumMismatch { rejectedSave = true }
            try require(rejectedSave, "Save after image substitution was not stopped.")
            var blocked = false
            do { _ = try local.reopen() } catch LocalDraftReadError.checksumMismatch { blocked = true }
            try require(blocked, "Substituted image reopened as verified.")
            try require(try store.currentRevision("project.json") == revision, "Project or journal was changed.")
            try require(try Data(contentsOf: asset(local.draft)) == substitutedFixture, "Substituted fixture was overwritten.")
            return "PASS: different valid 72-byte PNG rejected by SHA-256; no decode, save, or overwrite."
        }
    }

    func testLegacyDraft() throws -> String {
        try withSyntheticCase { directory in
            let local = try SyntheticHarness(root: directory)
            try writeFixture(local.draft)
            let legacy = try JSONEncoder().encode(sample())
            try legacy.write(to: metadata(local.draft), options: .withoutOverwriting)
            var refused = false
            do { _ = try local.createOrReopen() }
            catch LocalDraftReadError.legacyProject { refused = true }
            try require(refused, "A checksum-free legacy draft was not refused.")
            var blocked = false
            do { _ = try local.save(width: 420, height: 900) }
            catch { blocked = true }
            try require(blocked, "Legacy editor could still save.")
            try require(try Data(contentsOf: metadata(local.draft)) == legacy, "Legacy project was silently migrated.")
            try require(try Data(contentsOf: asset(local.draft)) == fixture, "Legacy image was overwritten.")
            try require(try transactions(local.draft).records().isEmpty, "A legacy operation was published.")
            return "PASS: legacy draft without checksums refused; project and image unchanged, no migration."
        }
    }


    // Fixed stand-alone example only; do not read device screen metrics.
    static let displayReference = DisplayPreviewDimensions(width: 1170, height: 2532)!
    static let croppedViewport = DisplayPreviewDimensions(width: 585, height: 1266)!

    private func verifyDrawing(_ layout: DisplayPreviewLayout) throws {
        for container in [(360.0, 640.0), (Double.greatestFiniteMagnitude, Double.greatestFiniteMagnitude)] {
            guard let drawing = layout.drawing(maxWidth: container.0, maxHeight: container.1) else {
                throw HarnessFailure.check("No finite bounded synthetic drawing.")
            }
            try require(drawing.viewport.width.isFinite && drawing.viewport.height.isFinite &&
                        drawing.viewport.width > 0 && drawing.viewport.height > 0 &&
                        drawing.viewport.width <= min(container.0, DisplayPreviewLayout.maximumDrawingExtent) &&
                        drawing.viewport.height <= min(container.1, DisplayPreviewLayout.maximumDrawingExtent),
                        "Synthetic viewport exceeded bounds.")
            var rectangles = drawing.elements.map(\.visibleFrame)
            if let region = drawing.referenceVisible { rectangles.append(region) }
            for frame in rectangles {
                try require(frame.x.isFinite && frame.y.isFinite && frame.width.isFinite && frame.height.isFinite &&
                            frame.x >= 0 && frame.y >= 0 && frame.width > 0 && frame.height > 0 &&
                            frame.maxX <= drawing.viewport.width + 0.000001 &&
                            frame.maxY <= drawing.viewport.height + 0.000001,
                            "A visible synthetic fragment exceeded the drawing.")
            }
        }
        try require(layout.report.total == DisplayPreviewLayout.Element.allCases.count, "Unexpected sample block count.")
    }

    func testPreviewReference() throws -> String {
        let reference = Self.displayReference
        let layout = DisplayPreviewLayout(reference: reference, viewport: reference)
        try verifyDrawing(layout)
        try require(layout.report.fullyVisible == 13 && !layout.report.hasClipping,
                    "Reference sample must show all 13 blocks.")
        return "PASS: reference \(reference.label): 13 fully visible, 0 partial, 0 outside. Drawing only."
    }

    func testPreviewClipping() throws -> String {
        let reference = Self.displayReference
        let full = DisplayPreviewLayout(reference: reference, viewport: reference)
        let layout = DisplayPreviewLayout(reference: reference, viewport: Self.croppedViewport)
        try verifyDrawing(layout)
        try require(layout.placements.map(\.frame) == full.placements.map(\.frame), "Sample was silently relaid out.")
        try require(layout.report.fullyVisible == 0 && layout.report.partiallyVisible == 5 && layout.report.outside == 8,
                    "Expected the fixed half-size example to clip 5 blocks and hide 8.")
        return "PASS: 585 × 1266: 0 fully visible, 5 partial, 8 outside; fixed sample was not shrunk."
    }

    func testPreviewExtremes() throws -> String {
        let reference = Self.displayReference
        for pair in [(1, 8192), (8192, 1), (1, 1), (8192, 8192)] {
            guard let candidate = DisplayPreviewDimensions(width: pair.0, height: pair.1) else {
                throw HarnessFailure.check("Expected valid bounded test dimensions.")
            }
            let layout = DisplayPreviewLayout(reference: reference, viewport: candidate)
            try verifyDrawing(layout)
            if pair.0 == 1 || pair.1 == 1 {
                try require(layout.report.outside == 13, "Expected tiny dimension to hide all fixed reference blocks.")
            } else {
                try require(layout.report.fullyVisible == 13, "Expected larger drawing to contain the sample.")
            }
        }
        return "PASS: all four extreme synthetic sizes produced bounded geometry; no candidate-sized bitmap or resource-exhaustion test."
    }

    func testSelectedPreview(_ candidate: DisplayPreviewDimensions) throws -> String {
        let layout = DisplayPreviewLayout(reference: Self.displayReference, viewport: candidate)
        try verifyDrawing(layout)
        let report = layout.report
        return "PASS: \(candidate.label) (\(candidate.aspectLabel)): \(report.fullyVisible) fully visible, \(report.partiallyVisible) partial, \(report.outside) outside. Bounded synthetic drawing only; not iOS compatibility."
    }


    // V4 uses only explicit, verified Apple model references and a synthetic
    // fixed home screen. Never a real device screen or resolution operation.
    private func verifyHomeDrawing(_ layout: DisplayHomeLayout) throws {
        for container in [(360.0, 640.0), (Double.greatestFiniteMagnitude, Double.greatestFiniteMagnitude)] {
            guard let drawing = layout.drawing(maxWidth: container.0, maxHeight: container.1) else {
                throw HarnessFailure.check("No finite bounded phone mock.")
            }
            func inside(_ r: DisplayHomeLayout.Rect, _ bounds: DisplayHomeLayout.Rect) -> Bool {
                [r.x, r.y, r.width, r.height, r.maxX, r.maxY].allSatisfy(\.isFinite) &&
                    r.width > 0 && r.height > 0 &&
                    r.x + 0.000001 >= bounds.x && r.y + 0.000001 >= bounds.y &&
                    r.maxX <= bounds.maxX + 0.000001 && r.maxY <= bounds.maxY + 0.000001
            }
            let containerRect = DisplayHomeLayout.Rect(x: 0, y: 0,
                width: drawing.container.width, height: drawing.container.height)
            try require(containerRect.width <= DisplayHomeLayout.maximumDrawingExtent &&
                        containerRect.height <= DisplayHomeLayout.maximumDrawingExtent &&
                        inside(drawing.body, containerRect) && inside(drawing.screen, drawing.body) &&
                        inside(drawing.viewport, drawing.screen), "Phone body/screen/viewport exceeded bounds.")
            var fragments = drawing.elements.map(\.fragment)
            if let dock = drawing.dockBackground { fragments.append(dock) }
            for fragment in fragments {
                try require(inside(fragment.visibleFrame, drawing.viewport), "Visible mock fragment exceeded viewport.")
                if let full = fragment.fullFrame {
                    try require([full.x, full.y, full.width, full.height, full.maxX, full.maxY].allSatisfy {
                        $0.isFinite && abs($0) <= DisplayHomeLayout.maximumPrimitiveExtent
                    }, "Unbounded primitive reached mock drawing.")
                }
            }
        }
        try require(layout.report.total == 28, "Unexpected home-screen sample block count.")
    }

    func testHomeReference() throws -> String {
        let model = DisplayPhoneModel.iPhone16ProMax
        let layout = DisplayHomeLayout(model: model, viewport: model.native)
        try verifyHomeDrawing(layout)
        try require(layout.report.fullyVisible == 28 && !layout.report.hasClipping,
                    "Reference home screen must show all 28 blocks.")
        return "PASS: iPhone 16 Pro Max reference 1320 × 2868; 28 fully visible, 0 partial, 0 outside. Mock only."
    }

    func testHomeCrop() throws -> String {
        let model = DisplayPhoneModel.iPhone16ProMax
        let before = DisplayHomeLayout(model: model, viewport: model.native)
        let after = DisplayHomeLayout(model: model, viewport: model.halfExample)
        try verifyHomeDrawing(before)
        try verifyHomeDrawing(after)
        guard let a = before.drawing(maxWidth: 360, maxHeight: 640),
              let b = after.drawing(maxWidth: 360, maxHeight: 640),
              let clipped = b.elements.first(where: { $0.element == .app(4) }),
              let full = clipped.fragment.fullFrame else {
            throw HarnessFailure.check("Expected a visible, bounded clipped app icon.")
        }
        try require(a.body == b.body && a.screen == b.screen, "Mock body or screen changed with candidate.")
        try require(before.placements.map(\.frame) == after.placements.map(\.frame), "Home layout was silently changed.")
        try require(clipped.clipped && clipped.fragment.visibleFrame.width < full.width &&
                    clipped.fragment.visibleFrame.height < full.height, "Clipped icon lost its original frame.")
        try require(after.report.fullyVisible == 6 && after.report.partiallyVisible == 10 && after.report.outside == 12,
                    "Expected the centered half-size viewport to show 6 full, 10 partial and 12 outside.")
        return "PASS: 660 × 1434 centered example: 6 fully visible, 10 partial, 12 outside; same model body, original icon frames retained."
    }

    func testHomeModels() throws -> String {
        let expected: [(DisplayPhoneModel, Int, Int)] = [
            (.iPhone16ProMax, 1320, 2868), (.iPhone16Pro, 1206, 2622),
            (.iPhone15ProMax, 1290, 2796), (.iPhone16, 1179, 2556)
        ]
        for (model, width, height) in expected {
            try require(model.native.width == width && model.native.height == height,
                        "Unexpected published model reference.")
            let layout = DisplayHomeLayout(model: model, viewport: model.native)
            try verifyHomeDrawing(layout)
            try require(layout.report.fullyVisible == 28, "Reference home screen did not show all blocks.")
        }
        let maxModel = DisplayHomeLayout(model: .iPhone16ProMax, viewport: DisplayPhoneModel.iPhone16ProMax.native)
        let proModel = DisplayHomeLayout(model: .iPhone16Pro, viewport: DisplayPhoneModel.iPhone16Pro.native)
        guard let a = maxModel.drawing(maxWidth: 360, maxHeight: 640),
              let b = proModel.drawing(maxWidth: 360, maxHeight: 640) else {
            throw HarnessFailure.check("Missing model body geometry.")
        }
        try require(a.body != b.body, "Different models unexpectedly used identical body geometry.")
        return "PASS: four published model references checked, all 28 sample blocks visible at each reference; body proportions differ."
    }

    func testHomeExtremes() throws -> String {
        for model in DisplayPhoneModel.allCases {
            for pair in [(1, 8192), (8192, 1), (8192, 8192), (1, 1), (28, 1)] {
                guard let candidate = DisplayPreviewDimensions(width: pair.0, height: pair.1) else {
                    throw HarnessFailure.check("Unexpected invalid synthetic test dimensions.")
                }
                try verifyHomeDrawing(DisplayHomeLayout(model: model, viewport: candidate))
            }
        }
        return "PASS: extreme centered viewports stayed in the fixed phone screen; no candidate-sized bitmap or resource-exhaustion test."
    }

    func testSelectedHome(model: DisplayPhoneModel, candidate: DisplayPreviewDimensions) throws -> String {
        let layout = DisplayHomeLayout(model: model, viewport: candidate)
        let before = DisplayHomeLayout(model: model, viewport: model.native)
        try verifyHomeDrawing(layout)
        guard let a = before.drawing(maxWidth: 360, maxHeight: 640),
              let b = layout.drawing(maxWidth: 360, maxHeight: 640) else {
            throw HarnessFailure.check("Missing before/after model geometry.")
        }
        try require(a.body == b.body && a.screen == b.screen, "Selected drawing changed mock body or screen.")
        let report = layout.report
        return "PASS: \(model.title) · \(candidate.label): \(report.fullyVisible) fully visible, \(report.partiallyVisible) partial, \(report.outside) outside. Bounded centered mock only; not iOS compatibility."
    }

}
