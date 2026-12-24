import Combine
import CoreGraphics
import Foundation
import ImageIO
import UIKit

nonisolated enum TendiesScreen: String, Codable, CaseIterable, Identifiable {
    case lock
    case home

    var id: String { rawValue }
    var title: String { L(self == .lock ? "Экран блокировки" : "Домашний экран") }
}

nonisolated enum TendiesContentMode: String, Codable, CaseIterable {
    case fill
    case fit

    var title: String { L(self == .fill ? "Заполнить" : "По размеру") }
}

nonisolated enum TendiesResolution: String, Codable, CaseIterable, Identifiable {
    case device
    case compact = "1080x2340"
    case standard = "1170x2532"
    case dynamicIsland = "1179x2556"
    case pro = "1206x2622"
    case plus = "1290x2796"
    case proMax = "1320x2868"

    var id: String { rawValue }

    var title: String {
        self == .device ? L("Экран этого устройства") : rawValue
    }

    @MainActor
    func pixelSize() -> CGSize {
        if self != .device {
            let parts = rawValue.split(separator: "x").compactMap { Double($0) }
            if parts.count == 2 { return CGSize(width: parts[0], height: parts[1]) }
        }
        let bounds = UIScreen.main.nativeBounds
        if bounds.width > 0, bounds.height > 0 { return bounds.size }
        return CGSize(width: 1170, height: 2532)
    }
}

nonisolated struct TendiesRGBColor: Codable, Equatable {
    var red: Double = 0.02
    var green: Double = 0.02
    var blue: Double = 0.03

    var uiColor: UIColor {
        UIColor(red: red, green: green, blue: blue, alpha: 1)
    }
}

nonisolated struct TendiesLayer: Codable, Equatable {
    var sourceID: UUID?
    var mode: TendiesContentMode = .fill
    var scale: Double = 1
    var offsetX: Double = 0
    var offsetY: Double = 0
    var rotation: Double = 0
    var brightness: Double = 0
    var blur: Double = 0

    static let empty = TendiesLayer()

    mutating func resetTransform() {
        mode = .fill
        scale = 1
        offsetX = 0
        offsetY = 0
        rotation = 0
        brightness = 0
        blur = 0
    }
}

nonisolated struct TendiesDocument: Codable, Equatable {
    var name = L("Мои обои")
    var identifier = Int.random(in: 8000...9999)
    var resolution = TendiesResolution.device
    var background = TendiesRGBColor()
    var linksScreens = true
    var lock = TendiesLayer.empty
    var home = TendiesLayer.empty

    var draftAssetIDs: [UUID] { [lock.sourceID, home.sourceID].compactMap { $0 } }

    /// The local envelope must also be suitable for the app's preview renderer.
    func validateLocalDraft() throws {
        let channels = [background.red, background.green, background.blue]
        guard channels.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else {
            throw FileSafetyError.invalidFile
        }
        for layer in [lock, home] {
            guard (0.25...8).contains(layer.scale),
                  (-3...3).contains(layer.offsetX), (-3...3).contains(layer.offsetY),
                  (-180...180).contains(layer.rotation), (-1...1).contains(layer.brightness),
                  (0...40).contains(layer.blur) else { throw FileSafetyError.invalidFile }
        }
    }

    func layer(for screen: TendiesScreen) -> TendiesLayer {
        screen == .lock ? lock : home
    }

    mutating func setLayer(_ layer: TendiesLayer, for screen: TendiesScreen) {
        if screen == .lock { lock = layer } else { home = layer }
        if linksScreens {
            if screen == .lock { home = layer } else { lock = layer }
        }
    }
}

struct TendiesImageSource: Identifiable {
    let id: UUID
    let originalData: Data
    let preview: UIImage
    let pixelSize: CGSize
}

nonisolated enum TendiesEditorError: LocalizedError {
    case emptyImage
    case unsupportedImage
    case imageTooLarge
    case missingLockImage
    case invalidArchive
    case unsafeArchive
    case archiveTooLarge
    case unsupportedWallpaper
    case exportFailed
    case cancelled

    var errorDescription: String? {
        switch self {
        case .emptyImage: return L("Выбранное изображение пусто.")
        case .unsupportedImage: return L("Не удалось прочитать изображение. Выберите JPEG, PNG или HEIC.")
        case .imageTooLarge: return L("Изображение слишком большое. Максимум — 120 МБ и 80 мегапикселей.")
        case .missingLockImage: return L("Добавьте изображение для экрана блокировки.")
        case .invalidArchive: return L("Файл не является корректным архивом .tendies.")
        case .unsafeArchive: return L("Архив содержит небезопасные пути и не был открыт.")
        case .archiveTooLarge: return L("Пакет слишком большой. Максимальный распакованный размер — 768 МБ.")
        case .unsupportedWallpaper: return L("Редактор открывает статические обои. Анимированный пакет можно установить через обычный импорт.")
        case .exportFailed: return L("Не удалось создать пакет обоев.")
        case .cancelled: return L("Операция отменена.")
        }
    }
}

@MainActor
final class TendiesEditorModel: ObservableObject {
    @Published var document = TendiesDocument() {
        didSet { scheduleDraftSave() }
    }
    @Published var selectedScreen: TendiesScreen = .lock
    @Published private(set) var sources: [UUID: TendiesImageSource] = [:]
    @Published private(set) var undoStack: [TendiesDocument] = []
    @Published private(set) var redoStack: [TendiesDocument] = []
    @Published var isImporting = false
    @Published var isExporting = false
    @Published var exportProgress: Double = 0
    @Published var exportStatus = ""
    @Published var generatedURL: URL?
    @Published var errorMessage: String?
    @Published var notice: String?
    @Published private(set) var draftReady = false
    @Published private(set) var draftLoadError: String?
    @Published private(set) var draftConflict = false
    private var loadingDraft = false

    private let historyLimit = 40
    private var gestureSnapshot: TendiesDocument?
    private var draftSaveTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    private let draftStore = TendiesDraftStore()
    private var draftGeneration: UInt64 = 0

    var currentLayer: TendiesLayer { document.layer(for: selectedScreen) }
    var currentSource: TendiesImageSource? {
        guard let id = currentLayer.sourceID else { return nil }
        return sources[id]
    }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var canExport: Bool {
        guard let id = document.lock.sourceID else { return false }
        return sources[id] != nil && !isExporting && !isImporting
    }

    deinit {
        draftSaveTask?.cancel()
        exportTask?.cancel()
    }

    func preview(for screen: TendiesScreen) -> UIImage? {
        guard let id = document.layer(for: screen).sourceID else { return nil }
        return sources[id]?.preview
    }

    func sourceData(for layer: TendiesLayer) -> Data? {
        guard let id = layer.sourceID else { return nil }
        return sources[id]?.originalData
    }

    func selectImage(_ data: Data, for screen: TendiesScreen) async {
        isImporting = true
        defer { isImporting = false }
        do {
            let source = try await Task.detached(priority: .userInitiated) {
                try Self.makeImageSource(data: data)
            }.value
            recordHistory()
            sources[source.id] = source
            var layer = document.layer(for: screen)
            layer.sourceID = source.id
            layer.resetTransform()
            document.setLayer(layer, for: screen)
            generatedURL = nil
            notice = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func removeImage(for screen: TendiesScreen) {
        guard document.layer(for: screen).sourceID != nil else { return }
        recordHistory()
        var layer = document.layer(for: screen)
        layer.sourceID = nil
        layer.resetTransform()
        document.setLayer(layer, for: screen)
        generatedURL = nil
    }

    func openPackage(at url: URL) async {
        guard !isImporting, !isExporting else { return }
        isImporting = true
        defer { isImporting = false }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        do {
            let imported = try await TendiesExporter.importPackage(at: url)
            async let lockSource = Task.detached { try Self.makeImageSource(data: imported.lockData) }.value
            async let homeSource = Task.detached { () -> TendiesImageSource? in
                guard let data = imported.homeData else { return nil }
                return try Self.makeImageSource(data: data)
            }.value
            let lock = try await lockSource
            let home = try await homeSource
            recordHistory()
            sources[lock.id] = lock
            if let home { sources[home.id] = home }
            var next = TendiesDocument()
            next.name = imported.name
            next.identifier = imported.identifier
            if let resolution = imported.resolution { next.resolution = resolution }
            next.linksScreens = home == nil
            next.lock.sourceID = lock.id
            next.home.sourceID = home?.id ?? lock.id
            document = next
            selectedScreen = .lock
            generatedURL = nil
            notice = L("Пакет открыт как статический проект.")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func updateCurrentLayer(_ mutation: (inout TendiesLayer) -> Void) {
        var layer = currentLayer
        mutation(&layer)
        layer.scale = min(8, max(0.25, layer.scale))
        layer.offsetX = min(3, max(-3, layer.offsetX))
        layer.offsetY = min(3, max(-3, layer.offsetY))
        layer.rotation = min(180, max(-180, layer.rotation))
        layer.brightness = min(1, max(-1, layer.brightness))
        layer.blur = min(40, max(0, layer.blur))
        document.setLayer(layer, for: selectedScreen)
        generatedURL = nil
    }

    func beginGesture() {
        if gestureSnapshot == nil { gestureSnapshot = document }
    }

    func endGesture() {
        guard let snapshot = gestureSnapshot else { return }
        gestureSnapshot = nil
        guard snapshot != document else { return }
        undoStack.append(snapshot)
        if undoStack.count > historyLimit { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    func performChange(_ mutation: (inout TendiesDocument) -> Void) {
        recordHistory()
        mutation(&document)
        generatedURL = nil
    }

    func resetCurrentLayer() {
        performChange { document in
            var layer = document.layer(for: selectedScreen)
            layer.resetTransform()
            document.setLayer(layer, for: selectedScreen)
        }
    }

    func copyLockToHome() {
        performChange { document in
            document.linksScreens = false
            document.home = document.lock
        }
        selectedScreen = .home
        notice = L("Изображение и настройки скопированы на домашний экран.")
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(document)
        document = previous
        generatedURL = nil
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(document)
        document = next
        generatedURL = nil
    }

    func newDocument() {
        recordHistory()
        document = TendiesDocument()
        generatedURL = nil
        notice = L("Создан новый проект. Предыдущий доступен через кнопку отмены.")
    }

    private func recordHistory() {
        undoStack.append(document)
        if undoStack.count > historyLimit { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    func export() {
        guard !isExporting, !isImporting else { return }
        guard let lockData = sourceData(for: document.lock) else {
            errorMessage = TendiesEditorError.missingLockImage.localizedDescription
            return
        }
        let originalHomeData = sourceData(for: document.home)
        let homeData = originalHomeData ?? lockData
        var snapshot = document
        if originalHomeData == nil { snapshot.home = document.lock }
        isExporting = true
        exportProgress = 0.01
        exportStatus = L("Подготовка изображений…")
        errorMessage = nil
        notice = nil
        generatedURL = nil

        exportTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let url = try await TendiesExporter.export(
                    document: snapshot,
                    lockData: lockData,
                    homeData: homeData
                ) { progress, status in
                    Task { @MainActor [weak self] in
                        guard let self, self.isExporting else { return }
                        self.exportProgress = progress
                        self.exportStatus = status
                    }
                }
                await self?.finishExport(url)
            } catch {
                await self?.failExport(error)
            }
        }
    }

    private func finishExport(_ url: URL) {
        exportTask = nil
        isExporting = false
        generatedURL = url
        exportProgress = 1
        exportStatus = L("Готово")
        notice = L("Файл сохранён в разделе «Мои данные».")
        globallogger.log(L("[Обои] Создан пакет: %@", url.lastPathComponent))
    }

    private func failExport(_ error: Error) {
        exportTask = nil
        isExporting = false
        guard !Task.isCancelled else {
            exportProgress = 0
            exportStatus = ""
            return
        }
        errorMessage = error.localizedDescription
        exportStatus = L("Ошибка экспорта")
        globallogger.log(L("[Обои: ошибка экспорта] %@", Logger.russianDescription(of: error)))
    }

    func cancelExport() {
        exportTask?.cancel()
        exportTask = nil
        isExporting = false
        exportProgress = 0
        exportStatus = ""
        notice = L("Экспорт отменён.")
    }



    private func nextDraftGeneration() -> UInt64 {
        draftGeneration &+= 1
        return draftGeneration
    }

    private func scheduleDraftSave() {
        guard draftReady else { return }
        draftSaveTask?.cancel()
        let generation = nextDraftGeneration()
        let snapshot = document
        let lockData = sourceData(for: snapshot.lock)
        let homeData = sourceData(for: snapshot.home)
        let store = draftStore
        draftSaveTask = Task.detached(priority: .utility) { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            let failure = await store.save(
                snapshot: snapshot,
                lockData: lockData,
                homeData: homeData,
                generation: generation
            )
            if let failure { await self?.reportDraftFailure(failure, generation: generation) }
        }
    }

    private func reportDraftFailure(_ failure: TendiesDraftSaveFailure, generation: UInt64) {
        guard generation == draftGeneration else { return }
        switch failure {
        case .stale:
            draftSaveTask?.cancel()
            draftSaveTask = nil
            draftReady = false
            draftConflict = true
            draftLoadError = nil
        case .integrity(let message):
            draftSaveTask?.cancel()
            draftSaveTask = nil
            draftReady = false
            draftLoadError = message
        case .other(let message):
            errorMessage = RecoveryText.text("draftSaveFailed") + "\n" + message
        }
    }

    /// Explicit confirmed user action only; the newer stored draft is opened
    /// without writing any abandoned in-memory edits over it.
    func reloadConflictedDraft() async {
        guard draftConflict, !loadingDraft, !isImporting, !isExporting else { return }
        loadingDraft = true
        defer { loadingDraft = false }
        draftSaveTask?.cancel()
        draftSaveTask = nil
        _ = nextDraftGeneration()
        do {
            let result = try await draftStore.load()
            guard !Task.isCancelled else { return }
            sources = result?.1 ?? [:]
            document = result?.0 ?? TendiesDocument()
            undoStack.removeAll()
            redoStack.removeAll()
            gestureSnapshot = nil
            generatedURL = nil
            selectedScreen = .lock
            draftConflict = false
            draftLoadError = nil
            draftReady = true
        } catch {
            // Preserve the unsaved in-memory edits if even reloading fails.
            draftLoadError = RecoveryText.draftError(error)
        }
    }

    func restoreDraft() async {
        guard !draftReady, !draftConflict, !loadingDraft, draftLoadError == nil else { return }
        loadingDraft = true
        defer { loadingDraft = false }
        do {
            let result = try await draftStore.load()
            guard !Task.isCancelled else { return }
            // Do not turn on autosave if the editor changed during loading.
            guard document.lock.sourceID == nil, document.home.sourceID == nil,
                  sources.isEmpty, undoStack.isEmpty else { throw FileSafetyError.conflict }
            if let result {
                sources = result.1
                document = result.0
            }
            draftReady = true
        } catch {
            draftLoadError = RecoveryText.draftError(error)
        }
    }

    func saveDraftNow() {
        guard draftReady else { return }
        draftSaveTask?.cancel()
        draftSaveTask = nil
        let generation = nextDraftGeneration()
        let snapshot = document
        let lockData = sourceData(for: snapshot.lock)
        let homeData = sourceData(for: snapshot.home)
        let store = draftStore
        Task.detached(priority: .utility) { [weak self] in
            let failure = await store.save(
                snapshot: snapshot,
                lockData: lockData,
                homeData: homeData,
                generation: generation
            )
            if let failure { await self?.reportDraftFailure(failure, generation: generation) }
        }
    }

    fileprivate nonisolated static func makeImageSource(data: Data, id: UUID = UUID()) throws -> TendiesImageSource {
        guard !data.isEmpty else { throw TendiesEditorError.emptyImage }
        guard data.count <= 120 * 1024 * 1024 else { throw TendiesEditorError.imageTooLarge }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.intValue > 0, height.intValue > 0 else {
            throw TendiesEditorError.unsupportedImage
        }
        guard width.doubleValue * height.doubleValue <= 80_000_000 else {
            throw TendiesEditorError.imageTooLarge
        }
        let maxDimension = max(width.doubleValue, height.doubleValue)
        let previewMax = min(1400.0, maxDimension)
        let previewOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(previewMax)
        ]
        guard let previewCG = CGImageSourceCreateThumbnailAtIndex(source, 0, previewOptions as CFDictionary) else {
            throw TendiesEditorError.unsupportedImage
        }
        return TendiesImageSource(
            id: id,
            originalData: data,
            preview: UIImage(cgImage: previewCG),
            pixelSize: CGSize(width: width.doubleValue, height: height.doubleValue)
        )
    }
}

private nonisolated enum TendiesDraftSaveFailure: Sendable {
    case stale
    case integrity(String)
    case other(String)
}

private nonisolated struct TendiesDraftIntegrityFailure: Error {
    let message: String
}

private actor TendiesDraftStore {
    private var newestGeneration: UInt64 = 0
    private var reader = LocalDraftReader()
    private var openedRevision: LocalFileRevision?
    private var revisionConflict = false
    private var integrityFailure: String?

    private var directory: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/SwissKnife/TendiesEditor/Draft", isDirectory: true)
    }

    func save(snapshot: TendiesDocument, lockData: Data?, homeData: Data?, generation: UInt64) -> TendiesDraftSaveFailure? {
        guard generation > newestGeneration else { return nil }
        if revisionConflict { return .stale }
        if let integrityFailure { return .integrity(integrityFailure) }
        guard reader.loadVerified, let expected = openedRevision else {
            return .other(RecoveryText.text("draftLoadBlocked"))
        }
        let fm = FileManager.default
        let directory = self.directory
        do {
            // Serialize complete app-local editor saves, including immutable images
            // and retention, across live editor instances in this process.
            try OperationGate.draftEditor.run {
                let transactions = LocalFileTransactions(root: directory, allowed: ["project.json"])
                guard try transactions.currentRevision("project.json") == expected else {
                    throw LocalDraftRevisionError.changed
                }
                guard !expected.hasUnfinishedOperation else { throw FileSafetyError.unfinishedOperation }
                var images: [UUID: Data] = [:]
                for (layer, data) in [(snapshot.lock, lockData), (snapshot.home, homeData)] {
                    guard let id = layer.sourceID else { continue }
                    guard let data, !data.isEmpty, data.count <= LocalDraftReader.imageLimit else {
                        throw TendiesDraftIntegrityFailure(message: FileSafetyError.invalidFile.localizedDescription)
                    }
                    if let existing = images[id], existing != data {
                        throw TendiesDraftIntegrityFailure(message: FileSafetyError.conflict.localizedDescription)
                    }
                    images[id] = data
                }
                let candidate: Data
                let candidateDigests: [UUID: String]
                let previousDigests: [UUID: String]
                var missing: Set<UUID> = []
                do {
                    try snapshot.validateLocalDraft()
                    candidate = try LocalDraftReader.encode(snapshot, assetIDs: { $0.draftAssetIDs }, images: images)
                    candidateDigests = try LocalDraftReader.manifest(candidate, as: TendiesDocument.self,
                        assetIDs: { $0.draftAssetIDs }).digests
                    // Validate the opened version and every retained version before
                    // writing even a new image. A removed layer is not permission
                    // to ignore a changed/missing old image or legacy journal.
                    let versions = try transactions.retainedVersions() + [expected.projectBytes].compactMap { $0 }
                    previousDigests = try LocalDraftReader.combinedDigests(versions, as: TendiesDocument.self,
                        assetIDs: { $0.draftAssetIDs }, validateDocument: { try $0.validateLocalDraft() })
                    try LocalDraftReader.verifyAssets(previousDigests, root: directory)
                    for (id, hash) in candidateDigests {
                        if let previous = previousDigests[id] {
                            guard previous == hash else { throw LocalDraftReadError.checksumMismatch }
                        } else {
                            let url = directory.appendingPathComponent("\(id.uuidString).image")
                            if let existing = try LocalDraftReader.imageDigest(at: url) {
                                guard existing == hash else { throw LocalDraftReadError.checksumMismatch }
                            } else {
                                missing.insert(id)
                            }
                        }
                    }
                } catch {
                    throw TendiesDraftIntegrityFailure(message: RecoveryText.draftError(error))
                }
                let newBytes = missing.reduce(UInt64(0)) { $0 + UInt64(images[$1]?.count ?? 0) }
                try FileSafety.freeSpace(at: directory, required: newBytes)
                let existingFiles = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                var retainedImageBytes: UInt64 = 0
                for image in existingFiles where image.pathExtension == "image" {
                    let bytes = try FileSafety.regularSize(image, limit: 128 * 1024 * 1024)
                    guard bytes <= 512 * 1024 * 1024 - retainedImageBytes else { throw FileSafetyError.limitExceeded }
                    retainedImageBytes += bytes
                }
                guard newBytes <= 512 * 1024 * 1024 - retainedImageBytes else { throw FileSafetyError.limitExceeded }
                do {
                    for id in missing {
                        guard let data = images[id] else { throw FileSafetyError.invalidFile }
                        let url = directory.appendingPathComponent("\(id.uuidString).image")
                        // Do not replace an image that unexpectedly appeared since preflight.
                        guard try LocalDraftReader.imageDigest(at: url) == nil else { throw FileSafetyError.conflict }
                        // A partial new file after interruption is an inert orphan;
                        // exclusive creation must not overwrite an existing image.
                        try data.write(to: url, options: .withoutOverwriting)
                        let handle = try FileHandle(forWritingTo: url)
                        do { try handle.synchronize(); try handle.close() }
                        catch { try? handle.close(); throw error }
                    }
                    // Verify the exact candidate bytes on disk; project and
                    // checksums are published in one atomic journaled version.
                    try LocalDraftReader.verifyAssets(candidateDigests, root: directory)
                } catch {
                    throw TendiesDraftIntegrityFailure(message: RecoveryText.draftError(error))
                }
                let committed = try transactions.replace("project.json", with: candidate, matching: expected)
                openedRevision = committed
                newestGeneration = generation
                // Retention is separate from the verified save. Never adopt a version
                // written by another instance during retention.
                do {
                    if try transactions.records().count > 20 {
                        // Before retiring any version, recheck all referenced
                        // image bytes. Preserve legacy/unknown/orphan material.
                        let allVersions = try transactions.retainedVersions() + [candidate]
                        do {
                            let allDigests = try LocalDraftReader.combinedDigests(allVersions, as: TendiesDocument.self,
                                assetIDs: { $0.draftAssetIDs }, validateDocument: { try $0.validateLocalDraft() })
                            try LocalDraftReader.verifyAssets(allDigests, root: directory)
                        } catch { throw TendiesDraftIntegrityFailure(message: RecoveryText.draftError(error)) }
                        openedRevision = try transactions.pruneCompleted(keeping: 20, matching: committed)
                        let retained = try LocalDraftReader.combinedDigests(
                            try transactions.retainedVersions() + [candidate], as: TendiesDocument.self,
                            assetIDs: { $0.draftAssetIDs }, validateDocument: { try $0.validateLocalDraft() })
                        let retired = existingFiles.compactMap { url -> (URL, String)? in
                            guard url.pathExtension == "image",
                                  let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                                  url.lastPathComponent == "\(id.uuidString).image",
                                  retained[id] == nil, let digest = previousDigests[id] else { return nil }
                            return (url, digest)
                        }
                        // Never delete an unverified or previously unreferenced file.
                        for (url, digest) in retired {
                            guard try LocalDraftReader.imageDigest(at: url) == digest else {
                                throw TendiesDraftIntegrityFailure(message: RecoveryText.draftError(LocalDraftReadError.checksumMismatch))
                            }
                        }
                        for (url, _) in retired { try fm.removeItem(at: url) }
                    }
                } catch LocalDraftRevisionError.changed {
                    throw LocalDraftRevisionError.changed
                } catch let failure as TendiesDraftIntegrityFailure {
                    throw failure
                } catch {
                    DispatchQueue.main.async {
                        globallogger.log(RecoveryText.text("draftRetentionFailed") + " \(error.localizedDescription)")
                    }
                }
            }
        } catch LocalDraftRevisionError.changed {
            revisionConflict = true
            openedRevision = nil
            reader = LocalDraftReader()
            return .stale
        } catch let failure as TendiesDraftIntegrityFailure {
            openedRevision = nil
            reader = LocalDraftReader()
            integrityFailure = failure.message
            return .integrity(failure.message)
        } catch {
            DispatchQueue.main.async {
                globallogger.log(L("[Обои] Не удалось сохранить черновик: %@", Logger.russianDescription(of: error)))
            }
            return .other(error.localizedDescription)
        }
        return nil
    }

    func load() throws -> (TendiesDocument, [UUID: TendiesImageSource])? {
        // Every load begins unverified; even a failure before decoding keeps
        // the actor's independent autosave guard closed.
        reader = LocalDraftReader()
        openedRevision = nil
        let directory = self.directory
        return try OperationGate.draftEditor.run {
            let transactions = LocalFileTransactions(root: directory, allowed: ["project.json"])
            let before = try transactions.currentRevision("project.json")
            guard !before.hasUnfinishedOperation else { throw FileSafetyError.unfinishedOperation }
            let orphanAssets: Bool
            if !before.hasHistory {
                orphanAssets = try FileManager.default.contentsOfDirectory(
                    at: directory, includingPropertiesForKeys: nil
                ).contains { $0.pathExtension == "image" }
            } else {
                orphanAssets = false
            }
            // Legacy or damaged retained metadata must not become eligible
            // for automatic pruning once an editor starts.
            let previous = try LocalDraftReader.combinedDigests(
                try transactions.retainedVersions() + [before.projectBytes].compactMap { $0 },
                as: TendiesDocument.self, assetIDs: { $0.draftAssetIDs },
                validateDocument: { try $0.validateLocalDraft() })
            try LocalDraftReader.verifyAssets(previous, root: directory)
            let result = try reader.load(
                root: directory, allowMissingProject: !before.hasActiveHistory && !orphanAssets,
                documentType: TendiesDocument.self,
                assetIDs: { $0.draftAssetIDs },
                validateDocument: { try $0.validateLocalDraft() },
                decodeAsset: { id, data in
                    try TendiesEditorModel.makeImageSource(data: data, id: id)
                }
            )
            let after = try transactions.currentRevision("project.json")
            guard before == after, reader.loadVerified, reader.verifiedProjectBytes == after.projectBytes else {
                reader = LocalDraftReader()
                throw LocalDraftRevisionError.changed
            }
            openedRevision = after
            revisionConflict = false
            integrityFailure = nil
            return result
        }
    }
}
