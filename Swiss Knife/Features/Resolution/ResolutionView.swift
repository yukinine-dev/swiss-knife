import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The display feature is read-only until independent recovery is proven.
/// No engine connection or system-setting access is needed to view this screen.
struct ResolutionView: View {
    init(mgr: SwissKnifeManager) {}

    // Candidate dimensions exist only as ephemeral view state. They are never
    // passed to the display manager, stored as a system setting or applied.
    @State private var selectedPhone: DisplayPhoneModel = .iPhone16ProMax
    @State private var widthText = "1320"
    @State private var heightText = "2868"
    @State private var showAfter = true
    @State private var fullScreenPreview = false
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
        .onAppear { refresh() }
        .fullScreenCover(isPresented: $fullScreenPreview) {
            DisplayHomeFullScreen(model: $selectedPhone, widthText: $widthText,
                                  heightText: $heightText, showAfter: $showAfter)
        }
        .fileExporter(isPresented: $exporting, document: document,
                      contentType: .propertyList, defaultFilename: "SwissKnife-display-backup-unverified") { result in
            if case .failure(let error) = result { message = error.localizedDescription }
        }
    }

    private var previewSection: some View {
        Section(header: Text(RecoveryText.text("displayPreviewTitle"))) {
            Label(RecoveryText.text("displayPreviewSystemApplyBlocked"), systemImage: "lock.fill")
                .font(.headline)
            Text(RecoveryText.text("displayPreviewDisclaimer"))
                .foregroundColor(.secondary)
            DisplayHomePreviewPanel(model: $selectedPhone, widthText: $widthText,
                                    heightText: $heightText, showAfter: $showAfter, drawingHeight: 370)
            Button {
                fullScreenPreview = true
            } label: {
                Label(RecoveryText.text("displayPreviewFullScreen"), systemImage: "arrow.up.left.and.arrow.down.right")
            }
        }
    }

    private func refresh() {
        backupStatus = ResolutionManager.shared.backupInspection
    }
}

/// Shared controls use binding values in both the form and the full-screen
/// mock, so selecting a model or editing numbers updates only the illustration.
private struct DisplayHomePreviewPanel: View {
    @Environment(\.sizeCategory) private var sizeCategory
    private enum Field: Hashable { case width, height }
    @FocusState private var field: Field?
    @Binding var model: DisplayPhoneModel
    @Binding var widthText: String
    @Binding var heightText: String
    @Binding var showAfter: Bool
    var drawingHeight: CGFloat

    private var candidate: DisplayPreviewDimensions? {
        DisplayPreviewDimensions(widthText: widthText, heightText: heightText)
    }

    private var selected: DisplayPreviewDimensions? { showAfter ? candidate : model.native }

    private var modelBinding: Binding<DisplayPhoneModel> {
        Binding(get: { model }, set: { newModel in
            model = newModel
            setDimensions(newModel.native)
        })
    }

    private var comparisonPicker: some View {
        Picker(RecoveryText.text("displayPreviewCompare"), selection: $showAfter) {
            Text(RecoveryText.text("displayHomeBefore")).tag(false)
            Text(RecoveryText.text("displayHomeAfter")).tag(true)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker(RecoveryText.text("displayHomeModel"), selection: modelBinding) {
                ForEach(DisplayPhoneModel.allCases) { item in Text(item.title).tag(item) }
            }
            .pickerStyle(.menu)
            Text(RecoveryText.text("displayHomeModelReference") + ": " + model.native.label)
                .font(.caption.monospacedDigit())
            Menu(RecoveryText.text("displayPreviewPreset")) {
                Button(RecoveryText.text("displayHomeMatchModel") + " · " + model.native.label) { setDimensions(model.native) }
                Button(RecoveryText.text("displayHomeHalf") + " · " + model.halfExample.label) { setDimensions(model.halfExample) }
                Button(RecoveryText.text("displayHomeLandscape") + " · " + model.landscapeExample.label) { setDimensions(model.landscapeExample) }
            }
            if sizeCategory.isAccessibilityCategory {
                VStack(spacing: 8) { widthField; heightField }
            } else {
                HStack(spacing: 10) { widthField; heightField }
            }
            if sizeCategory.isAccessibilityCategory {
                comparisonPicker.pickerStyle(.menu)
            } else {
                comparisonPicker.pickerStyle(.segmented)
            }
            if let selected {
                let layout = DisplayHomeLayout(model: model, viewport: selected)
                let fit = layout.report
                Text("\(RecoveryText.text("displayPreviewFullyVisible")): \(fit.fullyVisible)/\(fit.total) · \(RecoveryText.text("displayPreviewPartial")): \(fit.partiallyVisible) · \(RecoveryText.text("displayPreviewOutside")): \(fit.outside)")
                    .font(.caption.monospacedDigit())
                    .foregroundColor(fit.hasClipping ? .orange : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                DisplayHomeCanvas(layout: layout, labels: (0..<DisplayHomeLayout.gridCount).map {
                    RecoveryText.text("displayHomeIcon\($0)")
                })
                .frame(height: drawingHeight)
                DisplayHomeFitSummary(layout: layout)
            } else {
                Text(RecoveryText.text("displayPreviewInvalid")).foregroundColor(.secondary)
            }
            Text(RecoveryText.text("displayHomeModelDisclaimer")).font(.caption).foregroundColor(.secondary)
            Text(RecoveryText.text("displayPreviewApproximate"))
                .font(.caption)
                .foregroundColor(.secondary)
            Link(RecoveryText.text("displayHomeAppleSpecs"), destination: URL(string: model.sourceURL)!)
                .font(.caption)
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button(RecoveryText.text("displayPreviewDone")) { field = nil }
            }
        }
    }

    private var widthField: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(RecoveryText.text("displayPreviewWidth")).font(.caption)
            TextField("px", text: boundedInput($widthText))
                .focused($field, equals: .width)
                .keyboardType(.numberPad)
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
                .accessibilityLabel(RecoveryText.text("displayPreviewWidth"))
        }
        .frame(maxWidth: .infinity)
    }

    private var heightField: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(RecoveryText.text("displayPreviewHeight")).font(.caption)
            TextField("px", text: boundedInput($heightText))
                .focused($field, equals: .height)
                .keyboardType(.numberPad)
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
                .accessibilityLabel(RecoveryText.text("displayPreviewHeight"))
        }
        .frame(maxWidth: .infinity)
    }

    private func setDimensions(_ value: DisplayPreviewDimensions) {
        widthText = String(value.width)
        heightText = String(value.height)
        showAfter = true
        field = nil
    }

    private func boundedInput(_ text: Binding<String>) -> Binding<String> {
        Binding(get: { text.wrappedValue }, set: { value in
            // Preserve invalid input as invalid; bound only the displayed text.
            text.wrappedValue = String(value.prefix(32))
            showAfter = true
        })
    }
}

/// Counts the rectangular regions in the centered toy viewport, not any
/// actual iOS safe area, fonts or the hardware cutout.
private struct DisplayHomeFitSummary: View {
    let layout: DisplayHomeLayout
    var body: some View {
        let fit = layout.report
        VStack(alignment: .leading, spacing: 4) {
            Text("\(layout.model.title) · \(layout.viewport.label) (\(layout.viewport.aspectLabel))")
                .font(.caption.weight(.medium).monospacedDigit())
            Text(RecoveryText.text("displayPreviewRelativeSize") + ": " +
                 String(format: "%.2f%% × %.2f%%", layout.relativeWidthPercent, layout.relativeHeightPercent))
                .font(.caption.monospacedDigit())
            Text(RecoveryText.text(fit.hasClipping ? "displayPreviewFitClipping" : "displayPreviewFitAll"))
                .font(.caption.weight(.medium))
                .foregroundColor(fit.hasClipping ? .orange : .secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

/// A full-screen app presentation of the same model and editable candidate.
/// No model, viewport or before/after selection is sent to any system writer.
private struct DisplayHomeFullScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var model: DisplayPhoneModel
    @Binding var widthText: String
    @Binding var heightText: String
    @Binding var showAfter: Bool

    var body: some View {
        NavigationView {
            GeometryReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Label(RecoveryText.text("displayPreviewSystemApplyBlocked"), systemImage: "lock.fill")
                            .font(.headline)
                        Text(RecoveryText.text("displayHomeShortWarning")).font(.caption)
                        DisplayHomePreviewPanel(model: $model, widthText: $widthText, heightText: $heightText,
                                                showAfter: $showAfter,
                                                drawingHeight: max(260, min(680, proxy.size.height - 288)))
                        Text(RecoveryText.text("displayPreviewDisclaimer")).font(.caption)
                    }
                    .padding()
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
            }
            .navigationTitle(RecoveryText.text("displayPreviewFullScreen"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(RecoveryText.text("displayPreviewDone")) { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

/// Stylized vector phone and generic home screen. Only the clipped toy
/// geometry reaches the renderer. No system screenshot, actual app contents,
/// private API, device-sized image or system change is part of this view.
private struct DisplayHomeCanvas: View {
    private struct IconSpec {
        let symbol: String
        let color: Color
        var ink: Color = .white
    }

    private static let grid: [IconSpec] = [
        .init(symbol: "message.fill", color: Color(red: 0.13, green: 0.76, blue: 0.34)),
        .init(symbol: "camera.fill", color: Color(red: 0.34, green: 0.39, blue: 0.46)),
        .init(symbol: "photo.fill", color: Color(red: 0.96, green: 0.76, blue: 0.34), ink: .white),
        .init(symbol: "calendar", color: Color(red: 0.95, green: 0.94, blue: 0.92), ink: Color(red: 0.86, green: 0.21, blue: 0.28)),
        .init(symbol: "map.fill", color: Color(red: 0.32, green: 0.71, blue: 0.49)),
        .init(symbol: "cloud.sun.fill", color: Color(red: 0.18, green: 0.54, blue: 0.94)),
        .init(symbol: "clock.fill", color: Color(red: 0.15, green: 0.17, blue: 0.22)),
        .init(symbol: "note.text", color: Color(red: 0.97, green: 0.75, blue: 0.16), ink: Color(red: 0.22, green: 0.19, blue: 0.10)),
        .init(symbol: "envelope.fill", color: Color(red: 0.18, green: 0.52, blue: 0.92)),
        .init(symbol: "music.note", color: Color(red: 0.93, green: 0.22, blue: 0.46)),
        .init(symbol: "book.fill", color: Color(red: 0.96, green: 0.50, blue: 0.18)),
        .init(symbol: "folder.fill", color: Color(red: 0.32, green: 0.64, blue: 0.93)),
        .init(symbol: "number", color: Color(red: 0.26, green: 0.28, blue: 0.32)),
        .init(symbol: "safari.fill", color: Color(red: 0.16, green: 0.55, blue: 0.92)),
        .init(symbol: "heart.fill", color: Color(red: 0.96, green: 0.90, blue: 0.92), ink: Color(red: 0.85, green: 0.19, blue: 0.39)),
        .init(symbol: "gearshape.fill", color: Color(red: 0.42, green: 0.47, blue: 0.54)),
        .init(symbol: "checkmark.circle.fill", color: Color(red: 0.45, green: 0.40, blue: 0.86)),
        .init(symbol: "creditcard.fill", color: Color(red: 0.22, green: 0.24, blue: 0.31)),
        .init(symbol: "newspaper.fill", color: Color(red: 0.94, green: 0.34, blue: 0.40)),
        .init(symbol: "bag.fill", color: Color(red: 0.17, green: 0.65, blue: 0.82)),
    ]

    private static let dock: [IconSpec] = [
        .init(symbol: "phone.fill", color: Color(red: 0.12, green: 0.76, blue: 0.34)),
        .init(symbol: "bubble.left.and.bubble.right.fill", color: Color(red: 0.14, green: 0.70, blue: 0.40)),
        .init(symbol: "safari.fill", color: Color(red: 0.18, green: 0.54, blue: 0.95)),
        .init(symbol: "music.note", color: Color(red: 0.93, green: 0.23, blue: 0.47)),
    ]

    let layout: DisplayHomeLayout
    let labels: [String]
    var onLayout: ((DisplayHomeLayout.Drawing) -> Void)? = nil

    var body: some View {
        GeometryReader { proxy in
            Canvas { context, canvasSize in
                guard let drawing = layout.drawing(maxWidth: Double(canvasSize.width),
                                                   maxHeight: Double(canvasSize.height)) else { return }
                let offset = CGPoint(x: (canvasSize.width - CGFloat(drawing.container.width)) / 2,
                                     y: (canvasSize.height - CGFloat(drawing.container.height)) / 2)
                func rect(_ frame: DisplayHomeLayout.Rect) -> CGRect {
                    CGRect(x: offset.x + CGFloat(frame.x), y: offset.y + CGFloat(frame.y),
                           width: CGFloat(frame.width), height: CGFloat(frame.height))
                }
                let body = rect(drawing.body), screen = rect(drawing.screen), viewport = rect(drawing.viewport)
                drawBody(body, screen: screen, context: context)
                let screenShape = Path(roundedRect: screen, cornerRadius: min(screen.width * 0.13, screen.height * 0.08))
                var glass = context
                glass.clip(to: screenShape)
                // Outside the fitted toy viewport is a tinted screen, not an
                // invented black-screen signal or device-compatibility result.
                glass.fill(Path(screen), with: .color(Color(red: 0.12, green: 0.18, blue: 0.29)))
                var sample = glass
                sample.clip(to: Path(viewport))
                drawWallpaper(in: viewport, context: sample)
                if let dock = drawing.dockBackground {
                    var c = sample
                    c.clip(to: Path(rect(dock.visibleFrame)))
                    let frame = dock.fullFrame.map(rect) ?? rect(dock.visibleFrame)
                    c.fill(Path(roundedRect: frame, cornerRadius: min(frame.width, frame.height) * 0.38),
                           with: .color(Color.white.opacity(0.23)))
                }
                for item in drawing.elements {
                    let visible = rect(item.fragment.visibleFrame)
                    var c = sample
                    c.clip(to: Path(visible))
                    if let frame = item.fragment.fullFrame {
                        drawElement(item.element, in: rect(frame), context: c)
                    } else {
                        // Extreme viewport: draw only the normal colored
                        // visible fragment, never a giant label or icon frame.
                        c.fill(Path(visible), with: .color(fragmentColor(item.element)))
                    }
                    if item.clipped {
                        let line = min(1.7, min(visible.width, visible.height) * 0.18)
                        if line > 0 {
                            sample.stroke(Path(visible.insetBy(dx: line / 2, dy: line / 2)),
                                          with: .color(Color.orange.opacity(0.96)), lineWidth: line)
                        }
                    }
                }
                drawIsland(in: screen, context: glass)
                context.stroke(screenShape, with: .color(Color.white.opacity(0.18)), lineWidth: 0.8)
            }
            .onAppear { notifyLayout(proxy.size) }
            .onChange(of: proxy.size) { size in notifyLayout(size) }
        }
        .accessibilityHidden(true)
    }

    private func notifyLayout(_ size: CGSize) {
        if let drawing = layout.drawing(maxWidth: Double(size.width), maxHeight: Double(size.height)) {
            onLayout?(drawing)
        }
    }

    private func drawBody(_ body: CGRect, screen: CGRect, context: GraphicsContext) {
        let metal = Color(red: 0.31, green: 0.32, blue: 0.36)
        if body.width >= 24 {
            let buttonWidth = max(1, body.width * 0.019)
            for fraction in [0.20, 0.30, 0.38] {
                let button = CGRect(x: body.minX - buttonWidth * 0.60, y: body.minY + body.height * fraction,
                                    width: buttonWidth, height: body.height * 0.055)
                context.fill(Path(roundedRect: button, cornerRadius: buttonWidth / 2), with: .color(metal))
            }
            let right = CGRect(x: body.maxX - buttonWidth * 0.35, y: body.minY + body.height * 0.31,
                               width: buttonWidth, height: body.height * 0.10)
            context.fill(Path(roundedRect: right, cornerRadius: buttonWidth / 2), with: .color(metal))
        }
        let radius = min(body.width * 0.145, body.height * 0.085)
        let outer = Path(roundedRect: body, cornerRadius: radius)
        context.fill(outer, with: .linearGradient(Gradient(colors: [
            Color(red: 0.57, green: 0.57, blue: 0.61), metal, Color(red: 0.12, green: 0.14, blue: 0.19)
        ]), startPoint: CGPoint(x: body.minX, y: body.minY), endPoint: CGPoint(x: body.maxX, y: body.maxY)))
        let inset = min(body.width, body.height) * 0.012
        let inner = body.insetBy(dx: inset, dy: inset)
        context.fill(Path(roundedRect: inner, cornerRadius: max(0, radius - inset)),
                     with: .color(Color(red: 0.035, green: 0.044, blue: 0.06)))
        context.stroke(outer, with: .color(Color.white.opacity(0.40)), lineWidth: min(1, body.width * 0.008))
    }

    private func drawWallpaper(in rect: CGRect, context: GraphicsContext) {
        context.fill(Path(rect), with: .linearGradient(Gradient(colors: [
            Color(red: 0.08, green: 0.15, blue: 0.37),
            Color(red: 0.19, green: 0.25, blue: 0.60),
            Color(red: 0.08, green: 0.50, blue: 0.54)
        ]), startPoint: CGPoint(x: rect.minX, y: rect.minY), endPoint: CGPoint(x: rect.maxX, y: rect.maxY)))
        let glow = CGRect(x: rect.minX - rect.width * 0.34, y: rect.minY + rect.height * 0.24,
                          width: rect.width * 1.24, height: rect.height * 0.55)
        context.fill(Path(ellipseIn: glow), with: .color(Color(red: 0.47, green: 0.37, blue: 0.82).opacity(0.32)))
        let wave = CGRect(x: rect.minX + rect.width * 0.25, y: rect.minY + rect.height * 0.62,
                          width: rect.width * 1.08, height: rect.height * 0.43)
        context.fill(Path(ellipseIn: wave), with: .color(Color(red: 0.20, green: 0.77, blue: 0.70).opacity(0.25)))
    }

    private func drawIsland(in screen: CGRect, context: GraphicsContext) {
        // Approximate silhouette only. Actual cutout/safe-area dimensions are
        // not inferred or used in the rectangular sample fit report.
        let pill = CGRect(x: screen.midX - screen.width * 0.145,
                          y: screen.minY + screen.height * 0.017,
                          width: screen.width * 0.29, height: screen.height * 0.031)
        context.fill(Path(roundedRect: pill, cornerRadius: pill.height / 2),
                     with: .color(Color(red: 0.015, green: 0.018, blue: 0.027)))
        let dot = pill.height * 0.27
        context.fill(Path(ellipseIn: CGRect(x: pill.maxX - pill.height * 0.50,
                                           y: pill.midY - dot / 2, width: dot, height: dot)),
                     with: .color(Color(red: 0.10, green: 0.13, blue: 0.21)))
    }

    private func fragmentColor(_ element: DisplayHomeLayout.Element) -> Color {
        switch element {
        case .app(let i): return Self.grid.indices.contains(i) ? Self.grid[i].color : .white
        case .dock(let i): return Self.dock.indices.contains(i) ? Self.dock[i].color : .white
        default: return .white.opacity(0.65)
        }
    }

    private func drawElement(_ element: DisplayHomeLayout.Element, in rect: CGRect, context: GraphicsContext) {
        switch element {
        case .time:
            drawText("9:41", in: rect, color: .white, weight: .semibold, maximum: 21, context: context)
        case .status:
            let gap = rect.width * 0.025
            let barWidth = rect.width * 0.052
            for index in 0..<4 {
                let height = rect.height * (0.20 + CGFloat(index) * 0.14)
                let bar = CGRect(x: rect.minX + CGFloat(index) * (barWidth + gap),
                                 y: rect.midY + rect.height * 0.28 - height,
                                 width: barWidth, height: height)
                context.fill(Path(roundedRect: bar, cornerRadius: barWidth * 0.28), with: .color(.white))
            }
            drawSymbol("wifi", in: CGRect(x: rect.minX + rect.width * 0.31, y: rect.minY,
                                          width: rect.width * 0.27, height: rect.height),
                       color: .white, fraction: 0.70, context: context)
            drawSymbol("battery.100", in: CGRect(x: rect.minX + rect.width * 0.60, y: rect.minY,
                                                 width: rect.width * 0.40, height: rect.height),
                       color: .white, fraction: 0.74, context: context)
        case .app(let index):
            guard Self.grid.indices.contains(index) else { return }
            drawIcon(Self.grid[index], label: labels.indices.contains(index) ? labels[index] : "App",
                     in: rect, context: context)
        case .dock(let index):
            guard Self.dock.indices.contains(index) else { return }
            drawIcon(Self.dock[index], label: nil, in: rect, context: context)
        case .pageDots:
            let dot = min(rect.height * 0.34, rect.width * 0.09)
            for i in 0..<3 {
                context.fill(Path(ellipseIn: CGRect(x: rect.midX + CGFloat(i - 1) * dot * 2.1 - dot / 2,
                                                   y: rect.midY - dot / 2, width: dot, height: dot)),
                             with: .color(Color.white.opacity(i == 1 ? 0.96 : 0.45)))
            }
        case .indicator:
            context.fill(Path(roundedRect: rect, cornerRadius: rect.height / 2), with: .color(Color.white.opacity(0.94)))
        }
    }

    private func drawIcon(_ spec: IconSpec, label: String?, in rect: CGRect, context: GraphicsContext) {
        let iconSize = min(rect.width * 0.91, rect.height * (label == nil ? 0.92 : 0.72))
        guard iconSize > 0 else { return }
        let tile = CGRect(x: rect.midX - iconSize / 2,
                          y: label == nil ? rect.midY - iconSize / 2 : rect.minY,
                          width: iconSize, height: iconSize)
        let path = Path(roundedRect: tile, cornerRadius: iconSize * 0.23)
        context.fill(path, with: .linearGradient(Gradient(colors: [spec.color, spec.color.opacity(0.84)]),
                                                startPoint: CGPoint(x: tile.minX, y: tile.minY),
                                                endPoint: CGPoint(x: tile.maxX, y: tile.maxY)))
        context.stroke(path, with: .color(Color.white.opacity(0.16)), lineWidth: min(0.9, iconSize * 0.018))
        drawSymbol(spec.symbol, in: tile, color: spec.ink, fraction: 0.48, context: context)
        if let label {
            let labelRect = CGRect(x: rect.minX, y: tile.maxY + rect.height * 0.025,
                                   width: rect.width, height: max(0, rect.maxY - tile.maxY - rect.height * 0.025))
            drawText(label, in: labelRect, color: .white, weight: .medium, maximum: 18, context: context)
        }
    }

    private func drawText(_ value: String, in rect: CGRect, color: Color,
                          weight: Font.Weight = .regular, maximum: CGFloat, context: GraphicsContext) {
        // Fit the actual resolved glyphs, not an estimated character width.
        // Measure the full label before the outer viewport clip. Thus short
        // and long labels fit at reference size; only genuine viewport crops
        // hide fragments in the candidate drawing.
        let available = CGSize(width: rect.width * 0.92, height: rect.height * 0.92)
        let measureLimit = CGSize(width: 4096, height: 4096)
        var pointSize = min(maximum, rect.height * 0.72)
        var c = context
        c.clip(to: Path(rect))
        for _ in 0..<4 {
            guard pointSize.isFinite, pointSize >= 2 else { return }
            let resolved = c.resolve(Text(value).font(.system(size: pointSize, weight: weight)).foregroundColor(color))
            let measured = resolved.measure(in: measureLimit)
            guard measured.width.isFinite, measured.height.isFinite,
                  measured.width > 0, measured.height > 0 else { return }
            if measured.width <= available.width && measured.height <= available.height {
                c.draw(resolved, at: CGPoint(x: rect.midX, y: rect.midY))
                return
            }
            pointSize *= min(0.90, min(available.width / measured.width, available.height / measured.height) * 0.94)
        }
    }

    private func drawSymbol(_ name: String, in rect: CGRect, color: Color,
                            fraction: CGFloat, context: GraphicsContext) {
        let pointSize = min(120, min(rect.width, rect.height) * fraction)
        guard pointSize >= 2 else { return }
        var c = context
        c.clip(to: Path(rect))
        c.draw(Text(Image(systemName: name)).font(.system(size: pointSize, weight: .semibold)).foregroundColor(color),
               at: CGPoint(x: rect.midX, y: rect.midY))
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
