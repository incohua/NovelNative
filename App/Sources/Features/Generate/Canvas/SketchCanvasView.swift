import NovelCore
import PencilKit
import SwiftUI
import UIKit

/// 涂鸦与扩图全屏画布工作模式。
enum SketchCanvasMode: Hashable, Sendable {
    case sketch
    case outpaint
}

/// 基于 iOS 原生 `PencilKit`（`PKCanvasView` + `PKToolPicker`）的涂鸦草图与画布外扩（Outpainting）全屏编辑器。
///
/// - 涂鸦模式：支持空白画布新建涂鸦或在现有成图上叠加色块草图，一键导出 64 倍数对齐 PNG 送入图生图或局部重绘。
/// - 外扩模式（有底图时可用）：按四向 64px 网格扩展画布并自动生成对齐源图 + 外扩蒙版衔接 `infill` 补全画面。
struct SketchCanvasView: View {
    private enum SketchExportTarget: Hashable {
        case img2img
        case inpaintMask
    }

    @Bindable var model: GenerateModel
    let sourceImageData: Data?

    private let baseDimensions: (width: Int, height: Int)

    @State private var mode: SketchCanvasMode
    @State private var sketchExportTarget: SketchExportTarget = .img2img
    @State private var canvasCoordinator = PencilKitCanvasController()
    @State private var hasDrawingStrokes = false
    @State private var canUndo = false
    @State private var canRedo = false
    @State private var margins = OutpaintMargins.zero
    @State private var isExporting = false
    @State private var exportTask: Task<Void, Never>?
    @State private var exportErrorMessage: String?
    @State private var toolPickerBottomInset: CGFloat = 0
    @State private var clearFeedbackCount = 0
    @State private var marginStepFeedbackCount = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    private var motionAnimation: Animation {
        AppMotion.snappy(reduceMotion: reduceMotion)
    }

    init(
        model: GenerateModel,
        sourceImageData: Data?,
        initialMode: SketchCanvasMode = .sketch
    ) {
        self.model = model
        self.sourceImageData = sourceImageData
        let rawDims: (width: Int, height: Int) =
            if let sourceImageData, let detected = DataImageView.pixelDimensions(from: sourceImageData) {
                detected
            } else {
                model.selectedResolution.dimensions
            }
        self.baseDimensions = rawDims
        _mode = State(initialValue: sourceImageData == nil ? .sketch : initialMode)
    }

    private var hasSourceImage: Bool {
        sourceImageData.map { !$0.isEmpty } ?? false
    }

    private var targetSketchSize: (width: Int, height: Int) {
        OutpaintCanvasProcessor.alignedCanvasSize(
            width: baseDimensions.width,
            height: baseDimensions.height
        )
    }

    private var outpaintTargetSize: (width: Int, height: Int) {
        OutpaintCanvasProcessor.alignedOutpaintSize(
            sourceWidth: baseDimensions.width,
            sourceHeight: baseDimensions.height,
            margins: margins
        )
    }

    private var canCommitCurrentMode: Bool {
        guard !isExporting else { return false }
        switch mode {
        case .sketch:
            if hasSourceImage {
                return sketchExportTarget == .img2img || hasDrawingStrokes
            }
            return hasDrawingStrokes
        case .outpaint:
            return margins.hasExpansion
        }
    }

    var body: some View {
        FullScreenCanvasChrome.NavigationContainer {
            ZStack {
                Color.black
                    .ignoresSafeArea()

                // 常驻涂鸦画布视图身份，切往「扩图」再切回时 100% 保留笔迹与撤销栈
                sketchStage
                    .opacity(mode == .sketch ? 1 : 0)
                    .allowsHitTesting(mode == .sketch)
                    .accessibilityHidden(mode != .sketch)

                if mode == .outpaint {
                    outpaintStage
                        .transition(.opacity)
                }
            }
            .animation(motionAnimation, value: mode)
            .navigationTitle(hasSourceImage ? "" : "涂鸦画布")
            .toolbar {
                toolbarContent
            }
            .safeAreaInset(edge: .bottom) {
                if mode == .outpaint {
                    outpaintControlsPanel
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .alert(
            "导出失败",
            isPresented: Binding(
                get: { exportErrorMessage != nil },
                set: { isPresented in
                    if !isPresented { exportErrorMessage = nil }
                }
            )
        ) {
            Button("好", role: .cancel) {
                exportErrorMessage = nil
            }
        } message: {
            if let exportErrorMessage {
                Text(exportErrorMessage)
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: clearFeedbackCount)
        .sensoryFeedback(.selection, trigger: marginStepFeedbackCount)
        .onChange(of: mode) { _, newMode in
            canvasCoordinator.setToolPickerVisible(newMode == .sketch)
        }
        .onDisappear {
            exportTask?.cancel()
            exportTask = nil
            canvasCoordinator.detach()
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("关闭", systemImage: AppSymbols.close) {
                guard !isExporting else { return }
                exportTask?.cancel()
                exportTask = nil
                canvasCoordinator.setToolPickerVisible(false)
                dismiss()
            }
            .disabled(isExporting)
            .accessibilityIdentifier(AccessibilityID.Sketch.closeButton)
        }

        ToolbarItem(placement: .principal) {
            if hasSourceImage {
                Picker("模式", selection: $mode.animation(motionAnimation)) {
                    Text("涂鸦").tag(SketchCanvasMode.sketch)
                    Text("扩图").tag(SketchCanvasMode.outpaint)
                }
                .pickerStyle(.segmented)
                .frame(width: 156)
                .accessibilityIdentifier(AccessibilityID.Sketch.modePicker)
            } else {
                Text("涂鸦画布")
                    .font(.headline)
            }
        }

        ToolbarItem(placement: .topBarTrailing) {
            Menu("画布操作", systemImage: AppSymbols.more) {
                if mode == .sketch {
                    Button("清空笔迹", systemImage: AppSymbols.delete, role: .destructive) {
                        canvasCoordinator.clear()
                        syncUndoState()
                        clearFeedbackCount += 1
                    }
                    .disabled(!hasDrawingStrokes)

                    Divider()

                    Button("重置缩放", systemImage: AppSymbols.resetDefault) {
                        canvasCoordinator.resetZoom()
                    }
                } else {
                    Button("重置边距", systemImage: AppSymbols.resetDefault) {
                        withAnimation(motionAnimation) {
                            margins = .zero
                        }
                    }
                    .disabled(!margins.hasExpansion)
                }
            }
            .labelStyle(.iconOnly)
            .menuOrder(.fixed)
            .accessibilityIdentifier(AccessibilityID.Sketch.moreMenu)
        }

        ToolbarItem(placement: .confirmationAction) {
            Button("完成", action: commitCurrentMode)
                .buttonStyle(.borderedProminent)
                .disabled(!canCommitCurrentMode)
                .accessibilityIdentifier(AccessibilityID.Sketch.doneButton)
        }
    }

    // MARK: - 涂鸦模式（PencilKit）

    private var sketchStage: some View {
        let size = targetSketchSize
        let aspect = Double(size.width) / Double(max(1, size.height))
        return VStack(spacing: 10) {
            HStack(spacing: 10) {
                FullScreenCanvasChrome.UndoRedoActions(
                    canUndo: canUndo,
                    canRedo: canRedo,
                    onUndo: {
                        canvasCoordinator.undo()
                        syncUndoState()
                    },
                    onRedo: {
                        canvasCoordinator.redo()
                        syncUndoState()
                    }
                )

                Spacer(minLength: 4)

                if hasSourceImage {
                    Picker("导出方式", selection: $sketchExportTarget) {
                        Text("图生图").tag(SketchExportTarget.img2img)
                        Text("仅重绘涂鸦").tag(SketchExportTarget.inpaintMask)
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 204)
                } else {
                    Text("\(size.width) × \(size.height)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)

            SketchPencilKitRepresentable(
                controller: canvasCoordinator,
                sourceImageData: sourceImageData,
                aspectRatio: aspect,
                isToolPickerVisible: mode == .sketch,
                onDrawingStateChanged: { hasStrokes, undoable, redoable in
                    hasDrawingStrokes = hasStrokes
                    canUndo = undoable
                    canRedo = redoable
                },
                onToolPickerBottomInsetChanged: { inset in
                    withAnimation(motionAnimation) {
                        toolPickerBottomInset = inset
                    }
                }
            )
            .aspectRatio(aspect, contentMode: .fit)
            .padding(.horizontal, 12)
            .padding(.bottom, max(16, toolPickerBottomInset + 8))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 画布外扩模式（Outpainting）

    private var outpaintStage: some View {
        let target = outpaintTargetSize
        let totalAspect = Double(target.width) / Double(max(1, target.height))
        let totalRawW = max(1.0, Double(baseDimensions.width + margins.left + margins.right))
        let totalRawH = max(1.0, Double(baseDimensions.height + margins.top + margins.bottom))

        return VStack(spacing: 12) {
            Text("\(baseDimensions.width)×\(baseDimensions.height) → \(target.width)×\(target.height)")
                .font(.footnote.monospacedDigit().weight(.medium))
                .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                .foregroundStyle(.secondary)
                .padding(.top, 8)

            GeometryReader { proxy in
                let canvasSize = proxy.size
                let innerWidth = canvasSize.width * (Double(baseDimensions.width) / totalRawW)
                let innerHeight = canvasSize.height * (Double(baseDimensions.height) / totalRawH)
                let innerX = canvasSize.width * (Double(margins.left) / totalRawW)
                let innerY = canvasSize.height * (Double(margins.top) / totalRawH)

                ZStack(alignment: .topLeading) {
                    TransparencyCheckerboardView(tileSize: 10)

                    if let sourceImageData {
                        DataImageView(
                            data: sourceImageData,
                            contentMode: .fill,
                            maxPixelSize: GalleryImagePipeline.ThumbnailTier.large.pixelSize
                        )
                        .frame(width: innerWidth, height: innerHeight)
                        .clipped()
                        .overlay {
                            Rectangle()
                                .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                        }
                        .offset(x: innerX, y: innerY)
                    }
                }
                .fullScreenCanvasFrame()
            }
            .aspectRatio(totalAspect, contentMode: .fit)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .animation(motionAnimation, value: margins)
        }
        .onAppear {
            canvasCoordinator.setToolPickerVisible(false)
        }
    }

    private var outpaintControlsPanel: some View {
        FullScreenCanvasChrome.ToolPod {
            HStack(spacing: 8) {
                quickExpandButton("四周 +128") {
                    withAnimation(motionAnimation) {
                        margins = OutpaintMargins(top: 128, bottom: 128, left: 128, right: 128)
                    }
                }
                quickExpandButton("横向 +256") {
                    withAnimation(motionAnimation) {
                        margins = OutpaintMargins(top: 0, bottom: 0, left: 128, right: 128)
                    }
                }
                quickExpandButton("纵向 +256") {
                    withAnimation(motionAnimation) {
                        margins = OutpaintMargins(top: 128, bottom: 128, left: 0, right: 0)
                    }
                }
                if margins.hasExpansion {
                    quickExpandButton("重置") {
                        withAnimation(motionAnimation) {
                            margins = .zero
                        }
                    }
                }
            }

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                marginStepper(title: "上", directionName: "上方", value: $margins.top)
                marginStepper(title: "下", directionName: "下方", value: $margins.bottom)
                marginStepper(title: "左", directionName: "左侧", value: $margins.left)
                marginStepper(title: "右", directionName: "右侧", value: $margins.right)
            }
        }
    }

    private func quickExpandButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.caption.weight(.semibold))
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
    }

    private func marginStepper(title: LocalizedStringKey, directionName: String, value: Binding<Int>) -> some View {
        let step = OutpaintCanvasProcessor.gridAlignment
        let canDecrement = value.wrappedValue >= step
        let canIncrement = value.wrappedValue + step <= 1_024

        return HStack(spacing: 6) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)

            Spacer(minLength: 4)

            Button {
                withAnimation(motionAnimation) {
                    value.wrappedValue = max(0, value.wrappedValue - step)
                }
                marginStepFeedbackCount += 1
            } label: {
                Image(systemName: AppSymbols.subtract)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(canDecrement ? Color.white : Color.white.opacity(0.32))
                    .frame(width: 28, height: 28)
                    .background(.white.opacity(0.12), in: .circle)
                    .contentShape(Circle().inset(by: -8))
            }
            .buttonStyle(.plain)
            .disabled(!canDecrement)
            .accessibilityLabel("减少\(directionName)外扩")

            Text("+\(value.wrappedValue)")
                .font(.footnote.monospacedDigit().weight(.medium))
                .foregroundStyle(.primary)
                .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                .frame(minWidth: 38, alignment: .center)

            Button {
                withAnimation(motionAnimation) {
                    value.wrappedValue = min(1_024, value.wrappedValue + step)
                }
                marginStepFeedbackCount += 1
            } label: {
                Image(systemName: AppSymbols.add)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(canIncrement ? Color.white : Color.white.opacity(0.32))
                    .frame(width: 28, height: 28)
                    .background(.white.opacity(0.12), in: .circle)
                    .contentShape(Circle().inset(by: -8))
            }
            .buttonStyle(.plain)
            .disabled(!canIncrement)
            .accessibilityLabel("增加\(directionName)外扩")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.white.opacity(0.08), in: .rect(cornerRadius: 12, style: .continuous))
    }

    // MARK: - 导出提交

    private func commitCurrentMode() {
        switch mode {
        case .sketch:
            let useMask = hasSourceImage && sketchExportTarget == .inpaintMask
            exportSketch(asInpaintMask: useMask)
        case .outpaint:
            exportOutpaint()
        }
    }

    private func syncUndoState() {
        canUndo = canvasCoordinator.canUndo
        canRedo = canvasCoordinator.canRedo
        hasDrawingStrokes = canvasCoordinator.hasStrokes
    }

    private func exportSketch(asInpaintMask: Bool) {
        guard !isExporting else { return }
        isExporting = true
        let target = targetSketchSize
        let bgData = sourceImageData
        let snapshot = canvasCoordinator.snapshotDrawingDataForExport()

        exportTask?.cancel()
        exportTask = Task { @MainActor in
            defer {
                isExporting = false
                exportTask = nil
            }
            let result = await Self.renderSketchExport(
                targetWidth: target.width,
                targetHeight: target.height,
                backgroundImageData: bgData,
                drawingData: snapshot?.drawingData,
                drawingBounds: snapshot?.canvasBounds ?? .zero,
                asInpaintMask: asInpaintMask
            )
            guard !Task.isCancelled else { return }
            guard let result else {
                exportErrorMessage = String(localized: "涂鸦画布渲染失败，请稍后重试")
                return
            }
            canvasCoordinator.setToolPickerVisible(false)
            model.applySketchCanvasResult(
                imageData: result.image,
                maskData: result.mask,
                dimensions: target
            )
            dismiss()
        }
    }

    private func exportOutpaint() {
        guard !isExporting, let sourceImageData, margins.hasExpansion else { return }
        isExporting = true
        let activeMargins = margins

        exportTask?.cancel()
        exportTask = Task { @MainActor in
            defer {
                isExporting = false
                exportTask = nil
            }
            let result = await Self.renderOutpaintExport(
                sourceImageData: sourceImageData,
                margins: activeMargins
            )
            guard !Task.isCancelled else { return }
            guard let result else {
                exportErrorMessage = String(localized: "画布外扩渲染失败，请稍后重试")
                return
            }
            canvasCoordinator.setToolPickerVisible(false)
            model.applySketchCanvasResult(
                imageData: result.expandedImageData,
                maskData: result.maskImageData,
                dimensions: (result.width, result.height)
            )
            dismiss()
        }
    }

    @concurrent
    private nonisolated static func renderSketchExport(
        targetWidth: Int,
        targetHeight: Int,
        backgroundImageData: Data?,
        drawingData: Data?,
        drawingBounds: CGRect,
        asInpaintMask: Bool
    ) async -> (image: Data, mask: Data?)? {
        let drawingImage: CGImage? = {
            guard let drawingData,
                drawingBounds.width > 1,
                drawingBounds.height > 1,
                let drawing = try? PKDrawing(data: drawingData),
                !drawing.strokes.isEmpty
            else {
                return nil
            }
            let scaleX = CGFloat(targetWidth) / drawingBounds.width
            let scaleY = CGFloat(targetHeight) / drawingBounds.height
            let renderScale = min(max(max(scaleX, scaleY), 1.0), 4.0)
            return drawing.image(from: drawingBounds, scale: renderScale).cgImage
        }()

        guard
            let composite = OutpaintCanvasProcessor.renderSketchComposite(
                targetWidth: targetWidth,
                targetHeight: targetHeight,
                backgroundImageData: backgroundImageData,
                drawingImage: drawingImage
            )
        else {
            return nil
        }
        let mask: Data? =
            if asInpaintMask, let drawingImage {
                OutpaintCanvasProcessor.renderSketchMask(
                    targetWidth: targetWidth,
                    targetHeight: targetHeight,
                    drawingImage: drawingImage
                )
            } else {
                nil
            }
        return (composite, mask)
    }

    @concurrent
    private nonisolated static func renderOutpaintExport(
        sourceImageData: Data,
        margins: OutpaintMargins
    ) async -> OutpaintCanvasResult? {
        OutpaintCanvasProcessor.expandCanvas(sourceImageData: sourceImageData, margins: margins)
    }
}

#if DEBUG
    #Preview("浅色 · 空白涂鸦") {
        SketchCanvasView(model: GenerateModel.preview(), sourceImageData: nil)
            .preferredColorScheme(.light)
    }

    #Preview("深色 · 空白涂鸦") {
        SketchCanvasView(model: GenerateModel.preview(), sourceImageData: nil)
            .preferredColorScheme(.dark)
    }
#endif
