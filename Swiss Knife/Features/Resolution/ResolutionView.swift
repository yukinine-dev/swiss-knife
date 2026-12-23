import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The display feature is read-only until independent recovery is proven.
/// No engine connection or system-setting access is needed to view this screen.
struct ResolutionView: View {
    init(mgr: SwissKnifeManager) {}

    // Candidate dimensions exist only as ephemeral view state. They are never
    // passed to the display manager, stored as a system setting or applied.
    private enum PreviewField: Hashable { case width, height }
    @FocusState private var editingField: PreviewField?
    @State private var widthText = ""
    @State private var heightText = ""
    @State private var backupStatus: ValidatedPlistBackup.Inspection = .missing
    @State private var document = DisplayBackupDocument()
    @State private var exporting = false
    @State private var message: String?

    private var reportedDimensions: DisplayPreviewDimensions? {
        let bounds = UIScreen.main.nativeBounds
        guard bounds.width.isFinite, bounds.height.isFinite,
              bounds.width > 0, bounds.height > 0,
              bounds.width <= CGFloat(DisplayPreviewDimensions.maximumDimension),
              bounds.height <= CGFloat(DisplayPreviewDimensions.maximumDimension) else { return nil }
        return DisplayPreviewDimensions(width: Int(bounds.width.rounded()), height: Int(bounds.height.rounded()))
    }

    private var reportedSize: String { reportedDimensions?.label ?? "—" }

    private var candidate: DisplayPreviewDimensions? {
        DisplayPreviewDimensions(widthText: widthText, heightText: heightText)
    }

    private var backupStatusKey: String {
        switch backupStatus {
        case .missing: return "displayBackupMissing"
        case .invalid: return "displayBackupInvalid"
        case .unverifiedDictionary: return "displayBackupUnverified"
        }
    }

    var body: some View {
        Form {
            Section(header: Text(RecoveryText.text("displayReadOnly"))) {
                Label(RecoveryText.text("displayReadOnly"), systemImage: "lock.shield")
                    .font(.headline)
                Text(RecoveryText.text("displayRecoveryRequired"))
                Text(RecoveryText.text("displayPresetNotProof"))
                    .foregroundColor(.secondary)
                HStack {
                    Text(RecoveryText.text("displayReportedSize"))
                    Spacer()
                    Text(reportedSize).monospacedDigit().foregroundColor(.secondary)
                }
            }

            previewSection

            Section(header: Text(RecoveryText.text("displayBackupTitle"))) {
                Text(RecoveryText.text(backupStatusKey))
                Text(RecoveryText.text("displayBackupWarning"))
                    .foregroundColor(.secondary)
                Button(RecoveryText.text("displayExportBackup")) {
                    do {
                        document = DisplayBackupDocument(data: try ResolutionManager.shared.backupForExport())
                        exporting = true
                    } catch { message = error.localizedDescription }
                }
                .disabled(backupStatus != .unverifiedDictionary)
                Button(RecoveryText.text("displayRefreshBackup")) { refresh() }
            }

            Section(header: Text(RecoveryText.text("deviceRecovery"))) {
                Text(RecoveryText.text("displayBlackScreenHelp"))
                Link(RecoveryText.text("appleHelp"), destination: URL(string: "https://support.apple.com/116940")!)
            }

            if let message {
                Section { Text(message).foregroundColor(.secondary) }
            }
        }
        .navigationTitle(L("Разрешение экрана"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button(RecoveryText.text("displayPreviewDone")) { editingField = nil }
            }
        }
        .onAppear {
            refresh()
            if widthText.isEmpty && heightText.isEmpty { resetPreview() }
        }
        .fileExporter(isPresented: $exporting, document: document,
                      contentType: .propertyList, defaultFilename: "SwissKnife-display-backup-unverified") { result in
            if case .failure(let error) = result { message = error.localizedDescription }
        }
    }

    private var previewSection: some View {
        Section(header: Text(RecoveryText.text("displayPreviewTitle"))) {
            Text(RecoveryText.text("displayPreviewDisclaimer"))
                .foregroundColor(.secondary)

            Menu(RecoveryText.text("displayPreviewPreset")) {
                Button(RecoveryText.text("displayPreviewCurrent")) { resetPreview() }
                    .disabled(reportedDimensions == nil)
                ForEach(DisplayPreset.catalog) { preset in
                    Button("\(preset.name) · \(preset.label)") {
                        widthText = String(preset.width)
                        heightText = String(preset.height)
                    }
                }
            }

            HStack {
                Text(RecoveryText.text("displayPreviewWidth"))
                Spacer()
                TextField("px", text: boundedInput($widthText))
                    .focused($editingField, equals: .width)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .accessibilityLabel(RecoveryText.text("displayPreviewWidth"))
            }
            HStack {
                Text(RecoveryText.text("displayPreviewHeight"))
                Spacer()
                TextField("px", text: boundedInput($heightText))
                    .focused($editingField, equals: .height)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .accessibilityLabel(RecoveryText.text("displayPreviewHeight"))
            }

            if let candidate {
                if let current = reportedDimensions {
                    HStack(alignment: .top, spacing: 12) {
                        DisplayPreviewCard(title: RecoveryText.text("displayPreviewCurrent"),
                                           dimensions: current, reference: current)
                        DisplayPreviewCard(title: RecoveryText.text("displayPreviewCandidate"),
                                           dimensions: candidate, reference: current)
                    }
                } else {
                    DisplayPreviewCard(title: RecoveryText.text("displayPreviewCandidate"),
                                       dimensions: candidate, reference: candidate)
                }
                Text(RecoveryText.text("displayPreviewApproximate"))
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                Text(RecoveryText.text("displayPreviewInvalid"))
                    .foregroundColor(.secondary)
            }

            Button(RecoveryText.text("displayPreviewReset")) { resetPreview() }
                .disabled(reportedDimensions == nil)

            Label(RecoveryText.text("displayPreviewSystemApplyBlocked"), systemImage: "lock.fill")
                .foregroundColor(.secondary)
                .accessibilityElement(children: .combine)
        }
    }

    private func boundedInput(_ text: Binding<String>) -> Binding<String> {
        Binding(get: { text.wrappedValue }, set: { value in
            // Retain invalid input as invalid instead of silently turning it
            // into a valid preset. Bound paste length for display only.
            text.wrappedValue = String(value.prefix(32))
        })
    }

    private func resetPreview() {
        guard let current = reportedDimensions else { return }
        widthText = String(current.width)
        heightText = String(current.height)
    }

    private func refresh() {
        backupStatus = ResolutionManager.shared.backupInspection
    }
}

/// A schematic, bounded vector drawing. No bitmap is created at the selected
/// resolution, and no part of this view can change iOS or its actual layout.
private struct DisplayPreviewCard: View {
    let title: String
    let dimensions: DisplayPreviewDimensions
    let reference: DisplayPreviewDimensions

    var body: some View {
        VStack(spacing: 8) {
            Text(title)
                .font(.caption.weight(.medium))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            GeometryReader { proxy in
                if let size = dimensions.fit(maxWidth: Double(proxy.size.width),
                                             maxHeight: Double(proxy.size.height)) {
                    DisplayPreviewMock(
                        elementScale: CGFloat(dimensions.schematicElementScale(reference: reference))
                    )
                    .frame(width: CGFloat(size.width), height: CGFloat(size.height))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(height: 230)
            Text(dimensions.label)
                .font(.caption.monospacedDigit())
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// A generic sample interface, not a reconstruction of SpringBoard.
private struct DisplayPreviewMock: View {
    let elementScale: CGFloat
    private let symbols = ["message.fill", "camera.fill", "music.note", "calendar",
                           "photo.fill", "map.fill", "gearshape.fill", "phone.fill"]

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            let radius = max(0, min(18, min(w, h) * 0.12))
            let tile = max(1, min(w / 5.6, min(w / 7.5 * elementScale, h / 9)))
            let gap = max(0.5, min(7, tile * 0.24))
            ZStack {
                RoundedRectangle(cornerRadius: radius)
                    .fill(LinearGradient(colors: [.indigo, .teal, .blue],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                // Very narrow or short canvases show only their silhouette.
                if w >= 48 && h >= 56 {
                    VStack(spacing: gap) {
                        Capsule().fill(Color.black.opacity(0.5))
                            .frame(width: min(w * 0.30, 36), height: min(4, h * 0.03))
                        Text("9:41")
                            .font(.system(size: min(23, max(7, tile)), weight: .semibold))
                            .foregroundColor(.white)
                        Spacer(minLength: 0)
                        ForEach(0..<2, id: \.self) { row in
                            HStack(spacing: gap) {
                                ForEach(0..<4, id: \.self) { column in
                                    ZStack {
                                        RoundedRectangle(cornerRadius: tile * 0.22)
                                            .fill(Color.white.opacity(0.24))
                                        Image(systemName: symbols[row * 4 + column])
                                            .font(.system(size: max(1, tile * 0.38)))
                                            .foregroundColor(.white)
                                    }
                                    .frame(width: tile, height: tile)
                                }
                            }
                        }
                        Spacer(minLength: 0)
                        Capsule().fill(Color.white.opacity(0.8))
                            .frame(width: w * 0.40, height: min(3, h * 0.025))
                    }
                    .padding(.vertical, min(7, h * 0.04))
                    .padding(.horizontal, min(4, w * 0.03))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(Color.primary.opacity(0.15)))
        }
        .accessibilityHidden(true)
    }
}

nonisolated struct DisplayBackupDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.propertyList]
    var data = Data()

    init(data: Data = Data()) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
        _ = try ValidatedPlistBackup.dictionary(data)
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        _ = try ValidatedPlistBackup.dictionary(data)
        return FileWrapper(regularFileWithContents: data)
    }
}
