//
//  ResolutionView.swift
//  Swiss Knife
//
//  Screen resolution editor for the hotd0g engine.
//  The editor stays inactive until hotd0g is started from the main screen
//  with "Запустить эксплойт" (Run exploit).
//

import SwiftUI
import UIKit

struct ResolutionView: View {
    @ObservedObject var mgr: SwissKnifeManager

    @State private var heightText = String(ResolutionView.nativeSize.height)
    @State private var widthText = String(ResolutionView.nativeSize.width)
    @State private var savedSize: ResolutionSize?
    @State private var originalSize: ResolutionSize?
    @State private var alertMessage: String?
    @State private var lockedRatio: Double?
    @State private var isConnected = ResolutionManager.isReady
    @State private var isBusy = false
    @State private var isApplying = false
    @State private var progressSuccess = false
    @State private var showingPresets = false
    @State private var showResetConfirmation = false
    @State private var showApplyConfirmation = false

    // MARK: - Device geometry

    private static var nativeSize: ResolutionSize {
        let bounds = UIScreen.main.nativeBounds
        return ResolutionSize(width: Int(bounds.width), height: Int(bounds.height))
    }

    private var native: ResolutionSize { Self.nativeSize }

    private var nativeDisplay: Display {
        Display(width: native.width, height: native.height)
    }

    private var model: String {
        var info = utsname()
        uname(&info)
        let machine = withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let matches = Display.catalog.filter { $0.models.contains { $0.ids.contains(machine) } }
        let row = matches.first { $0.id == nativeDisplay.id } ?? matches.first
        return row?.models.first { $0.ids.contains(machine) }?.name.components(separatedBy: " (").first ?? UIDevice.current.model
    }

    // MARK: - Input state

    private var targetSize: ResolutionSize? {
        guard let height = Int(heightText), let width = Int(widthText) else { return nil }
        let size = ResolutionSize(width: width, height: height)
        return size.isValid ? size : nil
    }

    private var targetDisplay: Display? {
        guard let size = targetSize else { return nil }
        return Display(width: size.width, height: size.height)
    }

    private var presetLabel: String {
        guard let size = targetSize else { return L("Другое") }
        if size == native { return L("Нативный") }
        let identifier = size.label
        return Display.catalog.contains { $0.id == identifier } ? identifier : L("Другое")
    }

    private var baselineSize: ResolutionSize {
        savedSize ?? originalSize ?? native
    }

    private var hasUnsavedChanges: Bool {
        guard let target = targetSize else { return true }
        return target != baselineSize
    }

    private var isCustomPreset: Bool {
        guard let target = targetSize else { return false }
        return target != native && presetLabel == L("Другое")
    }

    private var hasAspectRatioWarning: Bool {
        guard let row = targetDisplay else { return false }
        return abs(row.ratio / nativeDisplay.ratio - 1) > 0.005
    }

    // MARK: - Body

    var body: some View {
        Form {
            headerSection
            pixelsSection
            progressSection
            actionsSection
        }
        .navigationTitle(L("Разрешение экрана"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingPresets) {
            DisplayPicker(native: nativeDisplay, selectedID: targetDisplay?.id) { row in
                guard let row else {
                    lockedRatio = nil
                    return
                }
                heightText = String(row.height)
                widthText = String(row.width)
                if lockedRatio != nil { lockedRatio = Double(row.width) / Double(row.height) }
            }
        }
        .onAppear {
            refresh()
        }
        .confirmationDialog(L("Вернуть всё как было?"), isPresented: $showResetConfirmation, titleVisibility: .visible) {
            Button(L("Восстановить оригинал системы"), role: .destructive) { resetToNativeBase() }
            Button(L("Отмена"), role: .cancel) {}
        } message: {
            Text(L("Оригинальный plist будет восстановлен из резервной копии, интерфейс перезапустится."))
        }
        .confirmationDialog(L("Применить нестандартное разрешение?"), isPresented: $showApplyConfirmation, titleVisibility: .visible) {
            Button(L("Применить всё равно"), role: .destructive) { applyChanges() }
            Button(L("Отмена"), role: .cancel) {}
        } message: {
            Text(L("Размер %@ px не входит в список пресетов. При установке кастомного разрешения экран может стать чёрным или изображение может сместиться. Если это произойдёт — перезагрузите устройство и нажмите «Восстановить оригинал системы».", targetSize?.label ?? ""))
        }
        .resolutionScrollDismissesKeyboard()
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button(L("Готово")) {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
            }
        }

    }

    // MARK: - Sections

    private var headerSection: some View {
        Section {
            HStack {
                Text(model)
                    .font(.headline)
                Spacer()
                Text("\(native.height) × \(native.width)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundColor(.secondary)
            }
            if let originalSize {
                infoRow(L("Оригинал в бэкапе"), value: originalSize.label)
            }
        } header: {
            Text(L(ResolutionManager.isJailbreakMode ? "Кастомное разрешение" : "Дисплей"))
        } footer: {
            if !isConnected {
                Text(L("Нажмите «Запустить эксплойт» на главном экране, чтобы включить hotd0g."))
            }
        }
    }

    private var pixelsSection: some View {
        Section {
            Button { showingPresets = true } label: {
                HStack {
                    Text(L("Пресет")).foregroundColor(.primary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.footnote.bold())
                        .foregroundColor(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .disabled(!isConnected || isBusy)

            dimensionField(L("Высота"), text: input(height: true))
                .disabled(!isConnected || isBusy)
            dimensionField(L("Ширина"), text: input(height: false))
                .disabled(!isConnected || isBusy)

            Toggle(L("Зафиксировать соотношение сторон"), isOn: Binding(
                get: { lockedRatio != nil },
                set: { lockedRatio = $0 ? targetSize.map { Double($0.width) / Double($0.height) } : nil }
            ))
            .disabled(!isConnected || isBusy || (targetSize == nil && lockedRatio == nil))
        } header: {
            Text(L("Пиксели"))
        } footer: {
            if targetDisplay == nil {
                Text(L("Ширина 320–4096 px · Высота 480–4096 px"))
            }
        }
    }

    @ViewBuilder
    private var progressSection: some View {
        if isApplying || progressSuccess || alertMessage != nil {
            Section {
                RunningProgressBar(
                    isSuccess: progressSuccess && !isApplying && alertMessage == nil,
                    isError: alertMessage != nil,
                    errorMessage: alertMessage,
                    customStatus: isApplying ? "Применить разрешение экрана" : nil,
                    isActive: isApplying,
                    onDismiss: {
                        alertMessage = nil
                        progressSuccess = false
                    }
                )
                .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
            }
        }
    }

    private var actionsSection: some View {
        Section {
            Button {
                if isCustomPreset {
                    showApplyConfirmation = true
                } else {
                    applyChanges()
                }
            } label: {
                ActionRowLabel(
                    title: L("Применить разрешение экрана"),
                    systemImage: "paintpalette.fill",
                    tint: .blue,
                    titleColor: .primary,
                    isEmphasized: true
                )
            }
            .disabled(!isConnected || targetSize == nil || isBusy)

            Button {
                showResetConfirmation = true
            } label: {
                ActionRowLabel(
                    title: L("Восстановить оригинал системы"),
                    systemImage: "arrow.counterclockwise",
                    tint: .orange,
                    titleColor: .orange,
                    isEmphasized: false
                )
            }
            .disabled(!isConnected || isBusy)
        } header: {
            Text(L("Действия"))
        } footer: {
            if !ResolutionManager.isJailbreakMode {
                Text(L("Внимание: после смены разрешения возможен чёрный экран. Перед первой записью оригинальный plist целиком сохраняется в приложении; кнопка «Восстановить оригинал системы» вернёт его обратно."))
            }
        }
    }

    // MARK: - Rows and fields

    private func infoRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundColor(.secondary)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
        }
    }

    private func input(height: Bool) -> Binding<String> {
        Binding(get: { height ? heightText : widthText }, set: { text in
            let digits = String(text.filter { $0.isASCII && $0.isNumber }.prefix(4))
            if height { heightText = digits } else { widthText = digits }
            guard let ratio = lockedRatio, let value = Double(digits), value > 0 else { return }
            if height {
                widthText = String(Int((value * ratio).rounded()))
            } else {
                heightText = String(Int((value / ratio).rounded()))
            }
        })
    }

    private func dimensionField(_ title: String, text: Binding<String>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField(title, text: text)
                .keyboardType(.numberPad)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .multilineTextAlignment(.trailing)
                .frame(minWidth: 80, maxWidth: 160)
                .monospacedDigit()
                .accessibilityLabel(title)
                .accessibilityValue(text.wrappedValue)
        }
    }

    // MARK: - Actions

    private func refresh() {
        DispatchQueue.global(qos: .userInitiated).async {
            let started = ResolutionManager.isReady
            var saved: ResolutionSize?
            if started {
                saved = try? ResolutionManager.shared.currentOverride()
            }
            let original = ResolutionManager.shared.originalSize()
            DispatchQueue.main.async {
                isConnected = ResolutionManager.isReady
                savedSize = saved
                originalSize = original
                let baseline = saved ?? original ?? native
                heightText = String(baseline.height)
                widthText = String(baseline.width)
            }
        }
    }

    private func applyChanges() {
        guard ensureConnected(), let size = targetSize, !isBusy else { return }

        isBusy = true
        isApplying = true
        progressSuccess = false
        alertMessage = nil
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try ResolutionManager.shared.setResolution(width: size.width, height: size.height, nativeWidth: native.width, nativeHeight: native.height)
                ResolutionManager.applyDisplayStack()
                DispatchQueue.main.async {
                    savedSize = size
                    originalSize = ResolutionManager.shared.originalSize()
                    isBusy = false
                    isApplying = false
                    isConnected = ResolutionManager.isReady
                    progressSuccess = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                        mgr.respring()
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    isBusy = false
                    isApplying = false
                    isConnected = ResolutionManager.isReady
                    progressSuccess = false
                    alertMessage = error.localizedDescription
                }
            }
        }
    }

    private func resetToNativeBase() {
        guard ensureConnected(), !isBusy else { return }

        isBusy = true
        isApplying = true
        progressSuccess = false
        alertMessage = nil
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try ResolutionManager.shared.resetResolution()
                ResolutionManager.applyDisplayStack()
                DispatchQueue.main.async {
                    isBusy = false
                    isApplying = false
                    isConnected = ResolutionManager.isReady
                    savedSize = nil
                    let original = ResolutionManager.shared.originalSize()
                    originalSize = original
                    let restored = original ?? native
                    heightText = String(restored.height)
                    widthText = String(restored.width)
                    if lockedRatio != nil { lockedRatio = Double(restored.width) / Double(restored.height) }
                    progressSuccess = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                        mgr.respring()
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    isBusy = false
                    isApplying = false
                    isConnected = ResolutionManager.isReady
                    progressSuccess = false
                    alertMessage = error.localizedDescription
                }
            }
        }
    }

    private func ensureConnected() -> Bool {
        isConnected = ResolutionManager.isReady
        guard isConnected else {
            alertMessage = ResolutionManagerError.engineNotStarted.localizedDescription
            return false
        }
        return true
    }

}

private extension View {
    @ViewBuilder
    func resolutionScrollDismissesKeyboard() -> some View {
        if #available(iOS 16.0, *) {
            self.scrollDismissesKeyboard(.interactively)
        } else {
            self
        }
    }

    @ViewBuilder
    func resolutionPresentationDetents() -> some View {
        if #available(iOS 16.0, *) {
            self.presentationDetents([.medium, .large])
        } else {
            self
        }
    }
}
