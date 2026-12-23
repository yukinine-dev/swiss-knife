//
//  ResolutionManager.swift
//  Swiss Knife
//
//  Screen resolution override ("Custom Display") for the hotd0g engine.
//
//  Writes canvas_width / canvas_height to
//  /private/var/mobile/Library/Preferences/com.apple.iokit.IOMobileGraphicsFamily.plist
//  and restarts the display stack so SpringBoard picks the new canvas size.
//
//  The complete original plist is backed up before the first write, and
//  "Вернуть всё как было" restores those exact bytes instead of only deleting
//  the override plist. A deletion alone could leave the cached canvas size in
//  cfprefsd, and a synthesized width/height backup could record an already
//  overridden size.
//

import Foundation
import Darwin
#if canImport(UIKit)
import UIKit
#endif

nonisolated struct ResolutionSize: Equatable {
    static let widthRange = 320...4096
    static let heightRange = 480...4096

    let width: Int
    let height: Int

    var isValid: Bool {
        Self.widthRange.contains(width) && Self.heightRange.contains(height)
    }

    var label: String {
        "\(width) × \(height)"
    }
}

/// Built-in display presets (pixel sizes of common iPhones, portrait).
nonisolated struct DisplayPreset: Identifiable, Hashable {
    let name: String
    let width: Int
    let height: Int

    var id: String { "\(width)x\(height)" }
    var label: String { "\(width) × \(height)" }

    static let catalog: [DisplayPreset] = [
        DisplayPreset(name: "iPhone SE", width: 750, height: 1334),
        DisplayPreset(name: "iPhone XR / 11", width: 828, height: 1792),
        DisplayPreset(name: "iPhone 12 / 13 mini", width: 1080, height: 2340),
        DisplayPreset(name: "iPhone X / XS / 11 Pro", width: 1125, height: 2436),
        DisplayPreset(name: "iPhone 12 / 13 / 14", width: 1170, height: 2532),
        DisplayPreset(name: "iPhone 14 Pro / 15 / 15 Pro / 16", width: 1179, height: 2556),
        DisplayPreset(name: "iPhone 16 Pro / 17 / 17 Pro", width: 1206, height: 2622),
        DisplayPreset(name: "iPhone 8 Plus", width: 1242, height: 2208),
        DisplayPreset(name: "iPhone XS Max / 11 Pro Max", width: 1242, height: 2688),
        DisplayPreset(name: "iPhone 14 Plus", width: 1284, height: 2778),
        DisplayPreset(name: "iPhone 14 Pro Max / 15 Plus / 15 Pro Max / 16 Plus", width: 1290, height: 2796),
        DisplayPreset(name: "iPhone 16 Pro Max / 17 Pro Max", width: 1320, height: 2868)
    ].sorted { lhs, rhs in
        let lhsPixels = lhs.width * lhs.height
        let rhsPixels = rhs.width * rhs.height
        if lhsPixels != rhsPixels { return lhsPixels < rhsPixels }
        if lhs.width != rhs.width { return lhs.width < rhs.width }
        return lhs.height < rhs.height
    }
}

/// What the first write saw on disk. Kept next to the original plist bytes so
/// restore can be repeated safely even after the app is relaunched.
nonisolated struct ResolutionManifest: Codable {
    var originalExisted = false
    /// Size that was in the system plist before the first override (if any).
    var originalWidth: Int?
    var originalHeight: Int?
    /// Native UIScreen size reported when the override was applied.
    var nativeWidth: Int?
    var nativeHeight: Int?
    var appliedWidth: Int?
    var appliedHeight: Int?
    var lastApplied: Date?
    var osVersion: String?
    var device: String?

    var isApplied: Bool { appliedWidth != nil && appliedHeight != nil }

    var appliedSize: ResolutionSize? {
        guard let appliedWidth, let appliedHeight else { return nil }
        return ResolutionSize(width: appliedWidth, height: appliedHeight)
    }
}

nonisolated enum ResolutionManagerError: LocalizedError {
    case engineNotStarted
    case independentRecoveryUnavailable
    case invalidBounds
    case verificationFailed
    case invalidPlist(String)
    case ioFailed(String, String)
    case restoreFailed(String)

    var errorDescription: String? {
        switch self {
        case .independentRecoveryUnavailable:
            return RecoveryText.text("displayRecoveryRequired")
        case .engineNotStarted:
            return L("Движок hotd0g не запущен. Откройте экран разрешения ещё раз — соединение будет установлено автоматически.")
        case .invalidBounds:
            return L("Разрешение вне безопасных границ (ширина 320–4096 px, высота 480–4096 px).")
        case .verificationFailed:
            return L("Переопределение разрешения не удалось подтвердить после записи.")
        case .invalidPlist(let path):
            return L("Не удалось декодировать список свойств по пути «%@».", path)
        case .ioFailed(let path, let reason):
            return L("Ошибка ввода-вывода для «%@»: %@", path, reason)
        case .restoreFailed(let reason):
            return L("Не удалось вернуть оригинальное разрешение: %@. Резервная копия сохранена — повторите восстановление.", reason)
        }
    }
}

nonisolated final class ResolutionManager {
    static let shared = ResolutionManager()

    static let domain = "com.apple.iokit.IOMobileGraphicsFamily"
    static let prefsDirectory = "/private/var/mobile/Library/Preferences"
    static let prefsPlistName = "com.apple.iokit.IOMobileGraphicsFamily.plist"
    static let backupPlistName = "com.apple.iokit.IOMobileGraphicsFamily.native.plist"
    static let widthKey = "canvas_width"
    static let heightKey = "canvas_height"

    static let originalBackupName = "com.apple.iokit.IOMobileGraphicsFamily.plist.original"
    static let manifestName = "manifest.json"

    private let lock = NSRecursiveLock()

    // MARK: - Engine availability

    static var isJailbreakMode: Bool {
        let raw = UserDefaults.standard.string(forKey: "selectedExploitEngine") ?? ""
        return raw.caseInsensitiveCompare("Jailbreak") == .orderedSame
            || raw.caseInsensitiveCompare("Root") == .orderedSame
    }

    static var isReady: Bool {
        isJailbreakMode || Hotd0gEngine.isReady
    }

    // MARK: - Local storage (app container)

    private var toolsDirectoryURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("SwissKnifeTools/CustomDisplay", isDirectory: true)
    }

    var originalBackupURL: URL {
        toolsDirectoryURL.appendingPathComponent(Self.originalBackupName)
    }

    private var manifestURL: URL {
        toolsDirectoryURL.appendingPathComponent(Self.manifestName)
    }

    // MARK: - Manifest

    func manifest() -> ResolutionManifest {
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? ValidatedPlistBackup.decodeManifest(ResolutionManifest.self, from: data) else {
            return ResolutionManifest()
        }
        return manifest
    }

    private func saveManifest(_ manifest: ResolutionManifest) {
        do {
            try FileManager.default.createDirectory(at: toolsDirectoryURL, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(manifest).write(to: manifestURL, options: .atomic)
        } catch {
            // Manifest is diagnostic only; the original backup is the source of truth.
        }
    }

    var hasOriginalBackup: Bool {
        FileManager.default.fileExists(atPath: originalBackupURL.path)
    }

    /// Size that was on disk before the first override, if the backup is readable.
    func originalSize() -> ResolutionSize? {
        guard let data = try? Data(contentsOf: originalBackupURL),
              let dict = try? plistDictionary(data),
              let width = (dict[Self.widthKey] as? NSNumber)?.intValue,
              let height = (dict[Self.heightKey] as? NSNumber)?.intValue else {
            let manifest = manifest()
            guard let width = manifest.originalWidth, let height = manifest.originalHeight else { return nil }
            return ResolutionSize(width: width, height: height)
        }
        return ResolutionSize(width: width, height: height)
    }

    // MARK: - Reading

    /// Returns the currently written override, or nil when the system uses its
    /// native canvas size.
    func currentOverride() throws -> ResolutionSize? {
        lock.lock()
        defer { lock.unlock() }

        return try withPreferencesAccess(requireWritable: false) { prefsDir in
            let plistPath = (prefsDir as NSString).appendingPathComponent(Self.prefsPlistName)
            return try readSize(at: plistPath)
        }
    }

    // MARK: - Writing

    func setResolution(
        width: Int,
        height: Int,
        nativeWidth: Int,
        nativeHeight: Int,
        onLog: (String) -> Void = { _ in }
    ) throws {
        // Enforce admission at the mutation boundary, before any file access.
        do {
            try DisplayChangeAdmission.requireIndependentRecovery()
        } catch {
            throw ResolutionManagerError.independentRecoveryUnavailable
        }
        let size = ResolutionSize(width: width, height: height)
        guard size.isValid else {
            throw ResolutionManagerError.invalidBounds
        }

        lock.lock()
        defer { lock.unlock() }

        guard Self.isReady else {
            throw ResolutionManagerError.engineNotStarted
        }

        var capturedOriginal: Data?
        var originalExisted = false

        try withPreferencesAccess(requireWritable: true) { prefsDir in
            let plistPath = (prefsDir as NSString).appendingPathComponent(Self.prefsPlistName)

            // Fail closed: an unreadable, missing or malformed original must
            // never become an empty backup or an empty replacement dictionary.
            let snapshot = try ValidatedPlistBackup.capture(
                current: URL(fileURLWithPath: plistPath), backup: originalBackupURL
            )
            var dict = try plistDictionary(snapshot.current)
            originalExisted = true
            capturedOriginal = snapshot.original

            dict[Self.widthKey] = width
            dict[Self.heightKey] = height

            let data: Data
            do {
                data = try PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
            } catch {
                throw ResolutionManagerError.ioFailed(plistPath, error.localizedDescription)
            }

            // Never retry a failed atomic write with a truncating write.
            try data.write(to: URL(fileURLWithPath: plistPath), options: .atomic)

            guard try Data(contentsOf: URL(fileURLWithPath: plistPath)) == data else {
                throw ResolutionManagerError.verificationFailed
            }
            onLog("Записано: \(size.label) px (оригинал сохранён).")
        }

        var manifest = manifest()
        manifest.originalExisted = originalExisted || manifest.originalExisted
        if manifest.originalWidth == nil, let capturedOriginal,
           let dict = try? plistDictionary(capturedOriginal),
           let width = (dict[Self.widthKey] as? NSNumber)?.intValue,
           let height = (dict[Self.heightKey] as? NSNumber)?.intValue {
            manifest.originalWidth = width
            manifest.originalHeight = height
        }
        manifest.nativeWidth = nativeWidth
        manifest.nativeHeight = nativeHeight
        manifest.appliedWidth = size.width
        manifest.appliedHeight = size.height
        manifest.lastApplied = Date()
        manifest.osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        manifest.device = ResolutionManager.deviceIdentifier()
        saveManifest(manifest)

        _ = Self.updatePreferencesCache(width: width, height: height)
        Self.flushPreferencesCache(onLog: onLog)
        onLog("Сохранено: \(size.label) px.")
    }

    // MARK: - Restoring

    /// Restores the exact original plist bytes captured before the first write.
    /// Missing, empty or unreadable backups block restoration. The original backup
    /// is deliberately kept, so the restore can be repeated if something goes
    /// wrong while SpringBoard reloads the display.
    func restoreOriginal(onLog: (String) -> Void = { _ in }) throws {
        lock.lock()
        defer { lock.unlock() }

        guard Self.isReady else {
            throw ResolutionManagerError.engineNotStarted
        }

        let fm = FileManager.default
        var manifest = manifest()
        let originalBytes = try ValidatedPlistBackup.read(originalBackupURL)

        do {
            try withPreferencesAccess(requireWritable: true) { prefsDir in
                let plistPath = (prefsDir as NSString).appendingPathComponent(Self.prefsPlistName)
                let legacyBackup = (prefsDir as NSString).appendingPathComponent(Self.backupPlistName)

                try originalBytes.write(to: URL(fileURLWithPath: plistPath), options: .atomic)
                guard try Data(contentsOf: URL(fileURLWithPath: plistPath)) == originalBytes else {
                    throw ResolutionManagerError.restoreFailed("записанный plist не совпал с резервной копией")
                }
                onLog("Оригинальный plist восстановлен из резервной копии.")

                if fm.fileExists(atPath: legacyBackup) {
                    try? fm.removeItem(atPath: legacyBackup)
                }
            }
        } catch let error as ResolutionManagerError {
            throw error
        } catch {
            throw ResolutionManagerError.restoreFailed(error.localizedDescription)
        }

        manifest.appliedWidth = nil
        manifest.appliedHeight = nil
        manifest.lastApplied = Date()
        saveManifest(manifest)

        _ = Self.updatePreferencesCache(width: nil, height: nil)
        Self.flushPreferencesCache(onLog: onLog)
        onLog("Кэш настроек разрешения сброшен.")
    }

    /// Kept for compatibility with earlier call sites; now delegates to the
    /// byte-exact restore above.
    func resetResolution(onLog: (String) -> Void = { _ in }) throws {
        try restoreOriginal(onLog: onLog)
    }

    // MARK: - Applying

    /// Flushes preferences, crashes the display/backboard XPC services and
    /// terminates SpringBoard so the system reloads the canvas size.
    static func applyDisplayStack(onLog: (String) -> Void = { _ in }) {
        flushPreferencesCache(onLog: onLog)
        usleep(200_000)

        let displayServices = [
            "com.apple.backboard.hid.services",
            "com.apple.backboard.hid-services.xpc",
            "com.apple.backboard.display.services",
            "com.apple.iohideventsystem",
            "com.apple.backboard.TouchDeliveryPolicyServer"
        ]
        for service in displayServices {
            crashService(service, onLog: onLog)
        }
        usleep(400_000)

        killProcess("SpringBoard", signal: "-9", onLog: onLog)
        onLog("Системные службы дисплея перезапущены.")
    }

    static func flushPreferencesCache(onLog: (String) -> Void = { _ in }) {
        let services = [
            "com.apple.cfprefsd.daemon",
            "com.apple.cfprefsd.agent",
            "com.apple.cfprefsd.xpc.daemon",
            "com.apple.cfprefsd.xpc.agent"
        ]
        for service in services {
            crashService(service, onLog: onLog)
        }

        killProcess("cfprefsd", signal: "-9", onLog: onLog)
        usleep(800_000)
    }

    // MARK: - CFPreferences

    @discardableResult
    private static func updatePreferencesCache(width: Int?, height: Int?) -> Bool {
        let widthValue: CFPropertyList? = width.map { NSNumber(value: $0) }
        let heightValue: CFPropertyList? = height.map { NSNumber(value: $0) }

        CFPreferencesSetValue(widthKey as CFString, widthValue, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSetValue(heightKey as CFString, heightValue, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)

        return CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }

    // MARK: - File access

    private func withPreferencesAccess<T>(requireWritable: Bool, _ body: (String) throws -> T) throws -> T {
        // Jailbreak / Root mode: write directly to Preferences like ResSet16,
        // without the hotd0g engine.
        if Self.isJailbreakMode {
            let fm = FileManager.default
            if !fm.fileExists(atPath: Self.prefsDirectory) {
                do {
                    try fm.createDirectory(atPath: Self.prefsDirectory, withIntermediateDirectories: true)
                } catch {
                    throw ResolutionManagerError.ioFailed(Self.prefsDirectory, error.localizedDescription)
                }
            }
            if requireWritable {
                let probe = (Self.prefsDirectory as NSString).appendingPathComponent(".sk_resolution_probe")
                try? fm.removeItem(atPath: probe)
                guard fm.createFile(atPath: probe, contents: Data()) else {
                    throw ResolutionManagerError.ioFailed(Self.prefsDirectory, "Jailbreak/Root: нет прав на запись в Preferences")
                }
                try? fm.removeItem(atPath: probe)
            }
            return try body(Self.prefsDirectory)
        }

        guard Hotd0gEngine.isReady else {
            throw ResolutionManagerError.engineNotStarted
        }
        return try Hotd0gEngine.withAccess(
            path: Self.prefsDirectory,
            createDir: true,
            requireWritable: requireWritable
        ) { accessibleDir in
            try body(accessibleDir)
        }
    }

    private func plistDictionary(_ data: Data) throws -> [String: Any] {
        let object = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        guard let dict = object as? [String: Any] else {
            throw ResolutionManagerError.invalidPlist("plist не является словарём")
        }
        return dict
    }

    private func readSize(at path: String) throws -> ResolutionSize? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        guard let dict = try? plistDictionary(data),
              let width = (dict[Self.widthKey] as? NSNumber)?.intValue,
              let height = (dict[Self.heightKey] as? NSNumber)?.intValue else {
            return nil
        }
        return ResolutionSize(width: width, height: height)
    }

    private static func deviceIdentifier() -> String {
        #if canImport(UIKit)
        var systemInfo = utsname()
        uname(&systemInfo)
        let machine = withUnsafePointer(to: &systemInfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
        return "\(machine) / iOS \(UIDevice.current.systemVersion)"
        #else
        return ProcessInfo.processInfo.operatingSystemVersionString
        #endif
    }

    // MARK: - System services

    private static func crashService(_ name: String, onLog: (String) -> Void) {
        guard let serviceName = strdup(name) else { return }
        defer { free(serviceName) }
        xpc_crasher(serviceName)
        onLog("XPC: сброшена служба \(name).")
    }

    private static func killProcess(_ name: String, signal: String, onLog: (String) -> Void) {
        let fm = FileManager.default
        let searchPaths = ["/usr/bin/killall", "/bin/killall", "/var/jb/usr/bin/killall"]
        guard let executable = searchPaths.first(where: { fm.isExecutableFile(atPath: $0) }) else {
            onLog("killall не найден — процесс \(name) не остановлен.")
            return
        }

        var pid: pid_t = 0
        let args: [UnsafeMutablePointer<CChar>?] = [
            strdup("killall"),
            strdup(signal),
            strdup(name),
            nil
        ]
        defer {
            for arg in args where arg != nil { free(arg) }
        }

        guard posix_spawn(&pid, executable, nil, nil, args, environ) == 0 else {
            onLog("Не удалось запустить killall для \(name).")
            return
        }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 {
            if errno != EINTR { break }
        }
        onLog("Процесс \(name) получил сигнал \(signal).")
    }
}
