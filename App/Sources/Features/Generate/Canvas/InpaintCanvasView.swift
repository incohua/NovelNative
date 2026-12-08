import NovelCore
import SwiftUI

/// 全屏局部重绘蒙版涂抹与 Focused Inpainting 画布（B3）：
/// 基于原生 `UIScrollView` 支持双指捏合缩放与双指平移，单指专属涂抹与聚焦框选，互不劫持。
struct InpaintCanvasView: View {
    private enum CanvasTool: Hashable {
        case brush
        case eraser
        case focusBox
    }

    @Bindable var model: GenerateModel
    let sourceImageData: Data
    private let cachedImageAspectRatio: Double
    private let cachedSourceDimensions: (width: Int, height: Int)

    @State private var maskState: InpaintMaskState
    @State private var activeStrokePoints: [CGPoint] = []
    @State private var activeTool: CanvasTool = .brush
    @State private var normalizedBrushSize = 0.09
    @State private var strength: Double
    @State private var isMaskVisible = true
    @State private var resetZoomTrigger = 0

    /// Focused Inpainting 归一化选区矩形（`0...1`），`nil` 时为常规整图局部重绘。
    @State private var focusSelectionRect: CGRect?
    @State private var focusDragAnchor: CGPoint?
    @State private var minContextRatio = 0.25

    @State private var isCommittingMask = false
    @State private var clearFeedbackCount = 0
    @AccessibilityFocusState private var isCloseButtonFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    private var controlAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.22)
    }

    init(model: GenerateModel, sourceImageData: Data) {
        self.model = model
        self.sourceImageData = sourceImageData
        let dims = DataImageView.pixelDimensions(from: sourceImageData) ?? model.params.resolution.dimensions
        self.cachedSourceDimensions = dims
        if dims.height > 0 {
            self.cachedImageAspectRatio = Double(dims.width) / Double(dims.height)
        } else {
            self.cachedImageAspectRatio = model.currentAspectRatio
        }
        _maskState = State(initialValue: model.inpaintMaskState)
        _strength = State(initialValue: model.params.img2img?.strength ?? 0.70)
        _focusSelectionRect = State(initialValue: model.activeFocusedInpaintContext?.plan.selectionNormalizedRect)
        _minContextRatio = State(initialValue: model.activeFocusedInpaintContext?.plan.minContextRatio ?? 0.25)
    }

    private var imageAspectRatio: Double {
        cachedImageAspectRatio
    }

    private var activeFocusedPlanPreview: FocusedInpaintPlan? {
        guard let focusSelectionRect else { return nil }
        return FocusedInpaintProcessor.makePlan(
            sourceWidth: cachedSourceDimensions.width,
            sourceHeight: cachedSourceDimensions.height,
            normalizedSelection: focusSelectionRect,
            minContextRatio: minContextRatio
        )
    }

    var body: some View {
        FullScreenCanvasChrome.NavigationContainer {
            ZStack {
                Color.black
                    .ignoresSafeArea()

                canvasStage
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
            .navigationTitle("局部重绘")
            .toolbar {
                toolbarContent
            }
            .safeAreaInset(edge: .bottom) {
                bottomToolPod
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: clearFeedbackCount)
        .onAppear {
            isCloseButtonFocused = true
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("关闭", systemImage: AppSymbols.close, action: cancelInpaint)
                .accessibilityFocused($isCloseButtonFocused)
                .accessibilityIdentifier(AccessibilityID.Inpaint.closeButton)
        }

        ToolbarItem(placement: .topBarTrailing) {
            Menu("蒙版操作", systemImage: AppSymbols.more) {
                Button(
                    isMaskVisible ? "隐藏遮罩" : "显示遮罩",
                    systemImage: isMaskVisible ? AppSymbols.eyeSlash : AppSymbols.eye
                ) {
                    withAnimation(controlAnimation) {
                        isMaskVisible.toggle()
                    }
                }

                Button(
                    maskState.isInverted ? "取消反选" : "反选蒙版",
                    systemImage: AppSymbols.invertMask
                ) {
                    maskState.toggleInverted()
                }

                Button("清空蒙版", systemImage: AppSymbols.delete, role: .destructive) {
                    maskState.clear()
                    clearFeedbackCount += 1
                }
                .disabled(!maskState.hasPaintedRegion && !maskState.canUndo)

                if focusSelectionRect != nil {
                    Button("清除聚焦框", systemImage: AppSymbols.focusCrop, role: .destructive) {
                        withAnimation(controlAnimation) {
                            focusSelectionRect = nil
                        }
                    }
                }

                Divider()

                Button("重置缩放", systemImage: AppSymbols.resetDefault) {
                    resetZoomTrigger += 1
                }
            }
            .labelStyle(.iconOnly)
            .accessibilityIdentifier(AccessibilityID.Inpaint.moreMenu)
        }

        ToolbarItem(placement: .confirmationAction) {
            Button("完成", action: commitInpaintMask)
                .buttonStyle(.borderedProminent)
                .disabled(isCommittingMask)
                .accessibilityIdentifier(AccessibilityID.Inpaint.doneButton)
        }
    }

    private var canvasStage: some View {
        InpaintZoomScrollView(aspectRatio: imageAspectRatio, resetZoomTrigger: resetZoomTrigger) {
            ZStack {
                DataImageView(
                    data: sourceImageData,
                    contentMode: .fit,
                    maxPixelSize: GalleryImagePipeline.defaultFullImageMaxPixelSize
                )

                GeometryReader { proxy in
                    let size = proxy.size
                    ZStack {
                        if isMaskVisible {
                            Canvas { context, canvasSize in
                                var previewStrokes = maskState.strokes
                                if !activeStrokePoints.isEmpty {
                                    previewStrokes.append(
                                        MaskStroke(
                                            points: activeStrokePoints,
                                            normalizedLineWidth: normalizedBrushSize,
                                            isEraser: activeTool == .eraser
                                        )
                                    )
                                }
                                drawStrokes(
                                    previewStrokes,
                                    isInverted: maskState.isInverted,
                                    in: &context,
                                    size: canvasSize
                                )
                            }
                            .allowsHitTesting(false)
                        }

                        if let plan = activeFocusedPlanPreview {
                            focusedRegionOverlay(plan: plan, canvasSize: size)
                                .allowsHitTesting(false)
                        }
                    }
                    .contentShape(.rect)
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                handleCanvasDragChanged(value.location, in: size)
                            }
                            .onEnded { value in
                                handleCanvasDragEnded(value.location, in: size)
                            }
                    )
                }
            }
            .fullScreenCanvasFrame()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func focusedRegionOverlay(plan: FocusedInpaintPlan, canvasSize: CGSize) -> some View {
        let cropRect = CGRect(
            x: plan.cropNormalizedRect.minX * canvasSize.width,
            y: plan.cropNormalizedRect.minY * canvasSize.height,
            width: plan.cropNormalizedRect.width * canvasSize.width,
            height: plan.cropNormalizedRect.height * canvasSize.height
        )
        let selRect = CGRect(
            x: plan.selectionNormalizedRect.minX * canvasSize.width,
            y: plan.selectionNormalizedRect.minY * canvasSize.height,
            width: plan.selectionNormalizedRect.width * canvasSize.width,
            height: plan.selectionNormalizedRect.height * canvasSize.height
        )

        return Canvas { context, size in
            // 聚焦上下文框之外轻微压暗
            var outer = Path(CGRect(origin: .zero, size: size))
            outer.addRect(cropRect)
            context.fill(outer, with: .color(.black.opacity(0.45)), style: FillStyle(eoFill: true))

            // Minimum Context Area 红色半透明留白带（对齐官方 Focused Inpainting 视觉语义）
            var contextBand = Path(cropRect)
            contextBand.addRect(selRect)
            context.fill(contextBand, with: .color(.red.opacity(0.22)), style: FillStyle(eoFill: true))
            context.stroke(Path(cropRect), with: .color(.red.opacity(0.75)), lineWidth: 1.5)

            // 蓝色核心选区框（框内留空时整框重绘）
            if !maskState.hasPaintedRegion {
                context.fill(Path(selRect), with: .color(.blue.opacity(0.18)))
            }
            context.stroke(Path(selRect), with: .color(.blue.opacity(0.95)), lineWidth: 2.0)
        }
    }

    private var bottomToolPod: some View {
        FullScreenCanvasChrome.ToolPod {
            HStack(spacing: 8) {
                FullScreenCanvasChrome.UndoRedoActions(
                    canUndo: maskState.canUndo,
                    canRedo: maskState.canRedo,
                    onUndo: { maskState.undo() },
                    onRedo: { maskState.redo() }
                )

                Picker("工具", selection: $activeTool) {
                    Text("画笔").tag(CanvasTool.brush)
                    Text("橡皮").tag(CanvasTool.eraser)
                    Text("聚焦框").tag(CanvasTool.focusBox)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier(AccessibilityID.Inpaint.toolPicker)

                Menu {
                    Picker(
                        "重绘强度",
                        selection: Binding(
                            get: { Self.nearestStrengthPreset(to: strength) },
                            set: { selectStrength($0) }
                        )
                    ) {
                        ForEach(Self.strengthPresets, id: \.self) { candidate in
                            Text(candidate, format: .number.precision(.fractionLength(2)))
                                .tag(candidate)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Text("强度 \(strength.formatted(.number.precision(.fractionLength(2))))")
                        .font(.footnote.weight(.medium))
                        .monospacedDigit()
                        .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .background(.white.opacity(0.14), in: .capsule)
                }
                .menuOrder(.fixed)
                .fixedSize()
            }

            if activeTool == .focusBox {
                HStack(spacing: 10) {
                    Text("上下文")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                    Slider(value: $minContextRatio, in: 0.05...0.50, step: 0.05)
                    Text(minContextRatio, format: .percent.precision(.fractionLength(0)))
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                        .foregroundStyle(.white)
                        .frame(width: 38, alignment: .trailing)
                }
                .padding(.horizontal, 4)
            } else {
                FullScreenCanvasChrome.BrushSizeSlider(
                    value: $normalizedBrushSize,
                    range: 0.02...0.22
                )
            }
        }
    }

    private func handleCanvasDragChanged(_ location: CGPoint, in size: CGSize) {
        guard size.width > 1, size.height > 1 else { return }
        let nx = min(max(location.x / size.width, 0.0), 1.0)
        let ny = min(max(location.y / size.height, 0.0), 1.0)
        let nextPoint = CGPoint(x: nx, y: ny)

        if activeTool == .focusBox {
            if focusDragAnchor == nil {
                focusDragAnchor = nextPoint
            }
            guard let anchor = focusDragAnchor else { return }
            let minX = min(anchor.x, nextPoint.x)
            let minY = min(anchor.y, nextPoint.y)
            let width = abs(nextPoint.x - anchor.x)
            let height = abs(nextPoint.y - anchor.y)
            if width >= 0.04 && height >= 0.04 {
                focusSelectionRect = CGRect(x: minX, y: minY, width: width, height: height)
            }
            return
        }

        if let last = activeStrokePoints.last {
            let dx = nextPoint.x - last.x
            let dy = nextPoint.y - last.y
            if dx * dx + dy * dy < 0.000016 {
                return
            }
        }
        activeStrokePoints.append(nextPoint)
    }

    private func handleCanvasDragEnded(_ location: CGPoint, in size: CGSize) {
        if activeTool == .focusBox {
            focusDragAnchor = nil
            return
        }
        guard !activeStrokePoints.isEmpty else { return }
        maskState.appendStroke(
            MaskStroke(
                points: activeStrokePoints,
                normalizedLineWidth: normalizedBrushSize,
                isEraser: activeTool == .eraser
            )
        )
        activeStrokePoints.removeAll()
    }

    private func drawStrokes(
        _ strokes: [MaskStroke],
        isInverted: Bool,
        in context: inout GraphicsContext,
        size: CGSize
    ) {
        let minEdge = min(size.width, size.height)
        var layerContext = context
        layerContext.opacity = FullScreenCanvasChrome.maskOverlayOpacity
        layerContext.drawLayer { layer in
            if isInverted {
                layer.fill(
                    Path(CGRect(origin: .zero, size: size)),
                    with: .color(FullScreenCanvasChrome.maskTintColor)
                )
            }
            for stroke in strokes {
                guard let first = stroke.points.first else { continue }
                let width = max(4.0, CGFloat(stroke.normalizedLineWidth) * minEdge)
                let erasesPreview = isInverted ? !stroke.isEraser : stroke.isEraser
                var path = Path()
                let firstPt = CGPoint(x: first.x * size.width, y: first.y * size.height)
                if stroke.points.count == 1 {
                    path.addEllipse(
                        in: CGRect(x: firstPt.x - width / 2, y: firstPt.y - width / 2, width: width, height: width)
                    )
                    layer.blendMode = erasesPreview ? .destinationOut : .normal
                    layer.fill(path, with: .color(FullScreenCanvasChrome.maskTintColor))
                } else {
                    path.move(to: firstPt)
                    for pt in stroke.points.dropFirst() {
                        path.addLine(to: CGPoint(x: pt.x * size.width, y: pt.y * size.height))
                    }
                    layer.blendMode = erasesPreview ? .destinationOut : .normal
                    layer.stroke(
                        path,
                        with: .color(FullScreenCanvasChrome.maskTintColor),
                        style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
                    )
                }
            }
        }
    }

    private static let strengthPresets: [Double] = [0.40, 0.55, 0.70, 0.85, 1.00]

    private static func nearestStrengthPreset(to value: Double) -> Double {
        strengthPresets.min(by: { abs($0 - value) < abs($1 - value) }) ?? 0.70
    }

    private func selectStrength(_ candidate: Double) {
        withAnimation(controlAnimation) {
            strength = candidate
        }
    }

    private func cancelInpaint() {
        dismiss()
    }

    private func commitInpaintMask() {
        guard !isCommittingMask else { return }
        isCommittingMask = true
        let capturedMask = maskState
        let capturedStrength = strength
        let capturedSource = sourceImageData
        let capturedFocusRect = focusSelectionRect
        let capturedContextRatio = minContextRatio
        let sourceDims = cachedSourceDimensions

        Task { @MainActor in
            if let focusRect = capturedFocusRect {
                let plan = FocusedInpaintProcessor.makePlan(
                    sourceWidth: sourceDims.width,
                    sourceHeight: sourceDims.height,
                    normalizedSelection: focusRect,
                    minContextRatio: capturedContextRatio
                )
                if let prepared = await FocusedInpaintProcessor.prepareCropAndMask(
                    sourceImageData: capturedSource,
                    maskState: capturedMask,
                    plan: plan
                ) {
                    let context = FocusedInpaintContext(
                        originalSourceData: capturedSource,
                        plan: plan,
                        maskPNGData: prepared.maskPNG
                    )
                    model.commitInpaintSession(
                        sourceImageData: prepared.croppedSourcePNG,
                        maskState: capturedMask,
                        strength: capturedStrength,
                        preRenderedMaskPNG: prepared.maskPNG,
                        preAlignedSourceData: prepared.croppedSourcePNG,
                        focusedContext: context
                    )
                    isCommittingMask = false
                    dismiss()
                    return
                }
            }

            let targetResolution = ResolutionPreset.matching(
                width: sourceDims.width,
                height: sourceDims.height
            )
            let alignedDims = targetResolution.dimensions
            let needsSourceResize =
                sourceDims.width != alignedDims.width
                || sourceDims.height != alignedDims.height
            async let renderedMaskPNG = InpaintMaskState.renderMaskPNGAsync(
                for: capturedMask,
                width: alignedDims.width,
                height: alignedDims.height
            )
            async let alignedSourceData: Data? =
                needsSourceResize
                ? ReferenceImageNormalizer.resizeImageToExactDimensions(
                    capturedSource,
                    width: alignedDims.width,
                    height: alignedDims.height
                )
                : capturedSource
            let (maskPNG, alignedSource) = await (renderedMaskPNG, alignedSourceData)
            model.commitInpaintSession(
                sourceImageData: capturedSource,
                maskState: capturedMask,
                strength: capturedStrength,
                preRenderedMaskPNG: maskPNG,
                preAlignedSourceData: alignedSource,
                focusedContext: nil
            )
            isCommittingMask = false
            dismiss()
        }
    }
}

#if DEBUG
    #Preview {
        InpaintCanvasView(model: GenerateModel.preview(), sourceImageData: Data())
    }
#endif
