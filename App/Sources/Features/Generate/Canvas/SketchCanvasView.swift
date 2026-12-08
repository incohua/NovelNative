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
    @State private var clearFeedbackCount = 0
    @State private var marginStepFeedbackCount = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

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

                switch mode {
                case .sketch:
                    sketchStage
                case .outpaint:
                    outpaintStage
                }
            }
            .navigationTitle(hasSourceImage ? "" : "涂鸦画布")
            .toolbar {
                toolbarContent
            }
            .safeAreaInset(edge: .bottom) {
                if mode == .outpaint {
                    outpaintControlsPanel
                }
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: clearFeedbackCount)
        .sensoryFeedback(.selection, trigger: marginStepFeedbackCount)
        .onDisappear {
            canvasCoordinator.setToolPickerVisible(false)
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("关闭", systemImage: AppSymbols.close) {
                canvasCoordinator.setToolPickerVisible(false)
                dismiss()
            }
            .accessibilityIdentifier(AccessibilityID.Sketch.closeButton)
        }

        ToolbarItem(placement: .principal) {
            if hasSourceImage {
                Picker("模式", selection: $mode) {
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
                } else {
                    Button("重置边距", systemImage: AppSymbols.resetDefault) {
                        margins = .zero
                    }
                    .disabled(!margins.hasExpansion)
                }
            }
            .labelStyle(.iconOnly)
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

            ZStack {
                if let sourceImageData {
                    DataImageView(
                        data: sourceImageData,
                        contentMode: .fit,
                        maxPixelSize: GalleryImagePipeline.defaultFullImageMaxPixelSize
                    )
                } else {
                    FullScreenCanvasChrome.blankSketchPaperColor
                }

                PencilKitCanvasRepresentable(
                    controller: canvasCoordinator,
                    isToolPickerVisible: mode == .sketch,
                    onDrawingStateChanged: { hasStrokes, undoable, redoable in
                        hasDrawingStrokes = hasStrokes
                        canUndo = undoable
                        canRedo = redoable
                    }
                )
            }
            .aspectRatio(aspect, contentMode: .fit)
            .fullScreenCanvasFrame()
            .padding(.horizontal, 12)
            .padding(.bottom, 108)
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
        }
        .onAppear {
            canvasCoordinator.setToolPickerVisible(false)
        }
    }

    private var outpaintControlsPanel: some View {
        FullScreenCanvasChrome.ToolPod {
            HStack(spacing: 8) {
                quickExpandButton("四周 +128") {
                    margins = OutpaintMargins(top: 128, bottom: 128, left: 128, right: 128)
                }
                quickExpandButton("横向 +256") {
                    margins = OutpaintMargins(top: 0, bottom: 0, left: 128, right: 128)
                }
                quickExpandButton("纵向 +256") {
                    margins = OutpaintMargins(top: 128, bottom: 128, left: 0, right: 0)
                }
                if margins.hasExpansion {
                    quickExpandButton("重置") {
                        margins = .zero
                    }
                }
            }

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                marginStepper(title: "上", value: $margins.top)
                marginStepper(title: "下", value: $margins.bottom)
                marginStepper(title: "左", value: $margins.left)
                marginStepper(title: "右", value: $margins.right)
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

    private func marginStepper(title: LocalizedStringKey, value: Binding<Int>) -> some View {
        let step = OutpaintCanvasProcessor.gridAlignment
        let canDecrement = value.wrappedValue >= step
        let canIncrement = value.wrappedValue + step <= 1_024

        return HStack(spacing: 6) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)

            Spacer(minLength: 4)

            Button {
                value.wrappedValue = max(0, value.wrappedValue - step)
                marginStepFeedbackCount += 1
            } label: {
                Image(systemName: AppSymbols.subtract)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(canDecrement ? Color.white : Color.white.opacity(0.32))
                    .frame(width: 28, height: 28)
                    .background(.white.opacity(0.12), in: .circle)
                    .contentShape(Circle().inset(by: -6))
            }
            .buttonStyle(.plain)
            .disabled(!canDecrement)
            .accessibilityLabel("减少外扩")

            Text("+\(value.wrappedValue)")
                .font(.footnote.monospacedDigit().weight(.medium))
                .foregroundStyle(.primary)
                .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                .frame(minWidth: 38, alignment: .center)

            Button {
                value.wrappedValue = min(1_024, value.wrappedValue + step)
                marginStepFeedbackCount += 1
            } label: {
                Image(systemName: AppSymbols.add)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(canIncrement ? Color.white : Color.white.opacity(0.32))
                    .frame(width: 28, height: 28)
                    .background(.white.opacity(0.12), in: .circle)
                    .contentShape(Circle().inset(by: -6))
            }
            .buttonStyle(.plain)
            .disabled(!canIncrement)
            .accessibilityLabel("增加外扩")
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
        isExporting = true
        let target = targetSketchSize
        let bgData = sourceImageData
        let drawingCGImage = canvasCoordinator.snapshotDrawingCGImage(
            targetWidth: target.width,
            targetHeight: target.height
        )

        Task {
            let result = await Self.renderSketchExport(
                targetWidth: target.width,
                targetHeight: target.height,
                backgroundImageData: bgData,
                drawingImage: drawingCGImage,
                asInpaintMask: asInpaintMask
            )

            isExporting = false
            canvasCoordinator.setToolPickerVisible(false)
            if let result {
                model.applySketchCanvasResult(
                    imageData: result.image,
                    maskData: result.mask,
                    dimensions: target
                )
            }
            dismiss()
        }
    }

    private func exportOutpaint() {
        guard let sourceImageData, margins.hasExpansion else { return }
        isExporting = true
        let activeMargins = margins

        Task {
            let result = await Self.renderOutpaintExport(
                sourceImageData: sourceImageData,
                margins: activeMargins
            )

            isExporting = false
            canvasCoordinator.setToolPickerVisible(false)
            if let result {
                model.applySketchCanvasResult(
                    imageData: result.expandedImageData,
                    maskData: result.maskImageData,
                    dimensions: (result.width, result.height)
                )
            }
            dismiss()
        }
    }

    @concurrent
    private nonisolated static func renderSketchExport(
        targetWidth: Int,
        targetHeight: Int,
        backgroundImageData: Data?,
        drawingImage: CGImage?,
        asInpaintMask: Bool
    ) async -> (image: Data, mask: Data?)? {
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

// MARK: - PencilKit 桥接控制器

@MainActor
private final class PencilKitCanvasController {
    weak var canvasView: PKCanvasView?
    let toolPicker = PKToolPicker()
    private weak var observedCanvasView: PKCanvasView?
    private var lastAppliedVisibility: Bool?

    var hasStrokes: Bool {
        !(canvasView?.drawing.strokes.isEmpty ?? true)
    }

    var canUndo: Bool {
        canvasView?.undoManager?.canUndo ?? false
    }

    var canRedo: Bool {
        canvasView?.undoManager?.canRedo ?? false
    }

    func undo() {
        canvasView?.undoManager?.undo()
    }

    func redo() {
        canvasView?.undoManager?.redo()
    }

    func clear() {
        canvasView?.drawing = PKDrawing()
    }

    func setToolPickerVisible(_ visible: Bool) {
        guard let canvasView else { return }
        if visible {
            if observedCanvasView !== canvasView {
                toolPicker.addObserver(canvasView)
                observedCanvasView = canvasView
            }
            let needsFirstResponder = canvasView.window != nil && !canvasView.isFirstResponder
            if lastAppliedVisibility != true || needsFirstResponder {
                toolPicker.setVisible(true, forFirstResponder: canvasView)
                if needsFirstResponder {
                    canvasView.becomeFirstResponder()
                }
                lastAppliedVisibility = canvasView.window != nil ? true : nil
            }
        } else {
            if lastAppliedVisibility != false || canvasView.isFirstResponder {
                toolPicker.setVisible(false, forFirstResponder: canvasView)
                if canvasView.isFirstResponder {
                    canvasView.resignFirstResponder()
                }
                lastAppliedVisibility = false
            }
        }
    }

    func snapshotDrawingCGImage(targetWidth: Int, targetHeight: Int) -> CGImage? {
        guard let canvasView else { return nil }
        let bounds = canvasView.bounds
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let scaleX = CGFloat(targetWidth) / bounds.width
        let scaleY = CGFloat(targetHeight) / bounds.height
        let renderScale = min(max(max(scaleX, scaleY), 1.0), 4.0)
        return canvasView.drawing.image(from: bounds, scale: renderScale).cgImage
    }
}

private struct PencilKitCanvasRepresentable: UIViewRepresentable {
    let controller: PencilKitCanvasController
    let isToolPickerVisible: Bool
    let onDrawingStateChanged: (Bool, Bool, Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onDrawingStateChanged: onDrawingStateChanged)
    }

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        canvas.drawingPolicy = .anyInput
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.delegate = context.coordinator
        controller.canvasView = canvas
        let showInitially = isToolPickerVisible
        Task { @MainActor in
            if showInitially {
                controller.setToolPickerVisible(true)
            }
        }
        return canvas
    }

    func updateUIView(_ uiView: PKCanvasView, context: Context) {
        context.coordinator.onDrawingStateChanged = onDrawingStateChanged
        controller.canvasView = uiView
        controller.setToolPickerVisible(isToolPickerVisible)
    }

    static func dismantleUIView(_ uiView: PKCanvasView, coordinator: Coordinator) {
        uiView.delegate = nil
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var onDrawingStateChanged: (Bool, Bool, Bool) -> Void

        init(onDrawingStateChanged: @escaping (Bool, Bool, Bool) -> Void) {
            self.onDrawingStateChanged = onDrawingStateChanged
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            onDrawingStateChanged(
                !canvasView.drawing.strokes.isEmpty,
                canvasView.undoManager?.canUndo ?? false,
                canvasView.undoManager?.canRedo ?? false
            )
        }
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
