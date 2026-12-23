//
//  ResolutionManager.swift
//  Swiss Knife
//
//  Read-only display diagnostics. This revision contains no display-system
//  write, restoration, cache-flush or restart implementation.
//

import Foundation

nonisolated struct ResolutionSize: Equatable {
    static let widthRange = 320...4096
    static let heightRange = 480...4096

    let width: Int
    let height: Int

    // Input bounds are display metadata only, not a safety/compatibility claim.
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
    /// Previously reported UIScreen size (diagnostic metadata only).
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
            return RecoveryText.text("displayRecoveryRequired")
        case .invalidBounds:
            return L("Разрешение вне границ ввода. Попадание в диапазон не означает безопасность.")
        case .verificationFailed:
            return L("Переопределение разрешения не удалось подтвердить после записи.")
        case .invalidPlist(let path):
            return L("Не удалось декодировать список свойств по пути «%@».", path)
        case .ioFailed(let path, let reason):
            return L("Ошибка ввода-вывода для «%@»: %@", path, reason)
        case .restoreFailed(let reason):
            return L("Восстановление дисплея не подтверждено: %@. Сохраните локальную копию для диагностики.", reason)
        }
    }
}

/// Legacy entry points intentionally fail closed. No code in this manager
/// connects to a system writer or restarts services; local copies are read-only.
nonisolated final class ResolutionManager {
    static let shared = ResolutionManager()
    // Legacy constants remain as identifiers only; the manager never accesses these system paths.
    static let domain = "com.apple.iokit.IOMobileGraphicsFamily"
    static let prefsDirectory = "/private/var/mobile/Library/Preferences"
    static let prefsPlistName = "com.apple.iokit.IOMobileGraphicsFamily.plist"
    static let backupPlistName = "com.apple.iokit.IOMobileGraphicsFamily.native.plist"
    static let widthKey = "canvas_width"
    static let heightKey = "canvas_height"
    static let originalBackupName = "com.apple.iokit.IOMobileGraphicsFamily.plist.original"
    static let manifestName = "manifest.json"

    static var isJailbreakMode: Bool {
        let raw = UserDefaults.standard.string(forKey: "selectedExploitEngine") ?? ""
        return raw.caseInsensitiveCompare("Jailbreak") == .orderedSame
            || raw.caseInsensitiveCompare("Root") == .orderedSame
    }
    static var isReady: Bool { false }

    private var toolsDirectoryURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("SwissKnifeTools/CustomDisplay", isDirectory: true)
    }

    var originalBackupURL: URL { toolsDirectoryURL.appendingPathComponent(Self.originalBackupName) }
    private var manifestURL: URL { toolsDirectoryURL.appendingPathComponent(Self.manifestName) }

    var backupInspection: ValidatedPlistBackup.Inspection {
        ValidatedPlistBackup.inspect(originalBackupURL)
    }

    /// Returns only an unverified local backup copy, suitable for user export.
    /// Dictionary format does not establish origin, compatibility or safe rollback.
    func backupForExport() throws -> Data {
        try ValidatedPlistBackup.read(originalBackupURL)
    }

    func manifest() -> ResolutionManifest {
        guard (try? FileSafety.regularSize(manifestURL, limit: 64 * 1024)) != nil,
              let data = try? Data(contentsOf: manifestURL), data.count <= 64 * 1024,
              let manifest = try? ValidatedPlistBackup.decodeManifest(ResolutionManifest.self, from: data) else {
            return ResolutionManifest()
        }
        return manifest
    }

    var hasOriginalBackup: Bool { backupInspection != .missing }

    /// Legacy local metadata only; never used as proof of the original setting.
    func originalSize() -> ResolutionSize? {
        guard let data = try? backupForExport(),
              let dict = try? ValidatedPlistBackup.dictionary(data),
              let width = (dict[Self.widthKey] as? NSNumber)?.intValue,
              let height = (dict[Self.heightKey] as? NSNumber)?.intValue else { return nil }
        return ResolutionSize(width: width, height: height)
    }

    func currentOverride() throws -> ResolutionSize? {
        throw ResolutionManagerError.independentRecoveryUnavailable
    }

    func setResolution(width: Int, height: Int, nativeWidth: Int, nativeHeight: Int,
                       onLog: (String) -> Void = { _ in }) throws {
        throw ResolutionManagerError.independentRecoveryUnavailable
    }

    func restoreOriginal(onLog: (String) -> Void = { _ in }) throws {
        throw ResolutionManagerError.independentRecoveryUnavailable
    }

    func resetResolution(onLog: (String) -> Void = { _ in }) throws {
        throw ResolutionManagerError.independentRecoveryUnavailable
    }

    static func applyDisplayStack(onLog: (String) -> Void = { _ in }) {
        onLog(RecoveryText.text("displayRecoveryRequired"))
    }

    static func flushPreferencesCache(onLog: (String) -> Void = { _ in }) {
        onLog(RecoveryText.text("displayRecoveryRequired"))
    }
}
