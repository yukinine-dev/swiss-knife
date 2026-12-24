import Foundation

nonisolated enum DraftRecoveryArchive {
    /// User-confirmed escape from a corrupt/conflicted local journal. Nothing is deleted:
    /// a verified export is created first, then the entire old draft is moved aside.
    static func archiveAndReset(root: URL, export: URL) throws {
        // No participating draft writer may run between verified export and archive.
        try SafeArchive.exportDirectory(root, to: export, afterVerifiedExport: {
            let archiveRoot = root.deletingLastPathComponent().appendingPathComponent("ArchivedDrafts")
            try FileSafety.directory(archiveRoot)
            let retained = archiveRoot.appendingPathComponent(UUID().uuidString)
            try FileManager.default.moveItem(at: root, to: retained)
            try FileSafety.directory(root)
        })
    }
}
