import NovelCore
import SwiftUI

/// 单张 Vibe 参考图的局部区域遮罩涂抹编辑器（对应 `/ai/encode-vibe` 的 `mask` 与 `crop_to_mask`）：
/// 复用 `InpaintZoomScrollView` + `InpaintMaskState`，双指缩放平移，单指圈选待提取区域。
struct VibeMaskEditorView: View {
    private enum Tool: Hashable {
        case brush
        case eraser
    }

    let sourceImageData: Data
    let initialMaskData: Data?
    let initialCropToMask: Bool
    let onCommit: (Data?, InpaintMaskState?, Bool) -> Void

    private let cachedDimensions: (width: Int, height: Int)
    private let cachedAspectRatio: Double

    @State private var maskState: InpaintMaskState
    @State private var hasEditedMask = false
    @State private var activeStrokePoints: [CGPoint] = []
    @State private var activeTool: Tool = .brush
    @State private var normalizedBrushSize = 0.11
    @State private var cropToMask: Bool
    @State private var isMaskVisible = true
    @State private var resetZoomTrigger = 0
    @State private var isRenderingMask = false
    @State private var clearFeedbackCount = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    private var controlAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.22)
    }

    init(
        sourceImageData: Data,
        initialMaskState: InpaintMaskState? = nil,
        initialMaskData: Data? = nil,
        initialCropToMask: Bool,
        onCommit: @escaping (Data?, InpaintMaskState?, Bool) -> Void
    ) {
        self.sourceImageData = sourceImageData
        self.initialMaskData = initialMaskData
        self.initialCropToMask = initialCropToMask
        self.onCommit = onCommit
        let dims = DataImageView.pixelDimensions(from: sourceImageData) ?? (832, 1216)
        self.cachedDimensions = dims
        self.cachedAspectRatio = dims.height > 0 ? Double(dims.width) / Double(dims.height) : 2.0 / 3.0
        _maskState = State(initialValue: initialMaskState ?? InpaintMaskState())
        _cropToMask = State(initialValue: initialCropToMask)
    }

    /// 按源图纵横比等比缩放遮罩导出尺寸（最长边不超过 `maxSide`，避免独立钳制宽高导致非方图遮罩畸变）。
    nonisolated static func proportionalMaskSize(
        sourceWidth: Int,
        sourceHeight: Int,
        maxSide: Int = 1_024
    ) -> (width: Int, height: Int) {
        let safeW = max(1, sourceWidth)
        let safeH = max(1, sourceHeight)
        let longest = max(safeW, safeH)
        let scale: Double = longest > maxSide ? Double(maxSide) / Double(longest) : 1.0
        let scaledW = min(max(64, Int((Double(safeW) * scale).rounded())), maxSide)
        let scaledH = min(max(64, Int((Double(safeH) * scale).rounded())), maxSide)
        return (scaledW, scaledH)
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
            .navigationTitle("区域遮罩")
            .toolbar {
                toolbarContent
            }
            .safeAreaInset(edge: .bottom) {
                bottomToolPod
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: clearFeedbackCount)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("关闭", systemImage: AppSymbols.close) {
                dismiss()
            }
            .accessibilityIdentifier(AccessibilityID.VibeMask.closeButton)
        }

        ToolbarItem(placement: .topBarTrailing) {
            Menu("遮罩操作", systemImage: AppSymbols.more) {
                Button(
                    isMaskVisible ? "隐藏遮罩" : "显示遮罩",
                    systemImage: isMaskVisible ? AppSymbols.eyeSlash : AppSymbols.eye
                ) {
                    withAnimation(controlAnimation) {
                        isMaskVisible.toggle()
                    }
                }

                Button(
                    maskState.isInverted ? "取消反选" : "反选遮罩",
                    systemImage: AppSymbols.invertMask
                ) {
                    maskState.toggleInverted()
                    hasEditedMask = true
                }

                Button("清空遮罩", systemImage: AppSymbols.delete, role: .destructive) {
                    maskState.clear()
                    hasEditedMask = true
                    clearFeedbackCount += 1
                }
                .disabled(
                    !maskState.hasPaintedRegion
                        && !maskState.canUndo
                        && (hasEditedMask || initialMaskData == nil)
                )

                Divider()

                Button("重置缩放", systemImage: AppSymbols.resetDefault) {
                    resetZoomTrigger += 1
                }
            }
            .labelStyle(.iconOnly)
            .accessibilityIdentifier(AccessibilityID.VibeMask.moreMenu)
        }

        ToolbarItem(placement: .confirmationAction) {
            Button("完成", action: commitMask)
                .buttonStyle(.borderedProminent)
                .disabled(isRenderingMask)
                .accessibilityIdentifier(AccessibilityID.VibeMask.doneButton)
        }
    }

    private var canvasStage: some View {
        InpaintZoomScrollView(
            aspectRatio: cachedAspectRatio,
            resetZoomTrigger: resetZoomTrigger
        ) {
            GeometryReader { proxy in
                let size = proxy.size
                ZStack {
                    DataImageView(
                        data: sourceImageData,
                        contentMode: .fit,
                        maxPixelSize: GalleryImagePipeline.defaultFullImageMaxPixelSize
                    )
                    .frame(width: size.width, height: size.height)

                    if isMaskVisible {
                        if !hasEditedMask, !maskState.hasPaintedRegion, let initialMaskData, !initialMaskData.isEmpty {
                            DataImageView(
                                data: initialMaskData,
                                contentMode: .fill,
                                maxPixelSize: 1_024
                            )
                            .frame(width: size.width, height: size.height)
                            .opacity(0.35)
                            .allowsHitTesting(false)
                        }

                        maskOverlay(in: size)
                            .allowsHitTesting(false)
                    }
                }
                .fullScreenCanvasFrame()
                .contentShape(.rect)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard size.width > 0, size.height > 0 else { return }
                            let pt = CGPoint(
                                x: min(max(value.location.x / size.width, 0), 1),
                                y: min(max(value.location.y / size.height, 0), 1)
                            )
                            activeStrokePoints.append(pt)
                        }
                        .onEnded { _ in
                            guard !activeStrokePoints.isEmpty else { return }
                            let stroke = MaskStroke(
                                points: activeStrokePoints,
                                normalizedLineWidth: normalizedBrushSize,
                                isEraser: activeTool == .eraser
                            )
                            maskState.appendStroke(stroke)
                            hasEditedMask = true
                            activeStrokePoints.removeAll(keepingCapacity: true)
                        }
                )
            }
        }
    }

    private func maskOverlay(in size: CGSize) -> some View {
        let minEdge = min(size.width, size.height)
        return Canvas { context, canvasSize in
            var layerContext = context
            layerContext.opacity = FullScreenCanvasChrome.maskOverlayOpacity
            layerContext.drawLayer { layer in
                if maskState.isInverted {
                    layer.fill(
                        Path(CGRect(origin: .zero, size: canvasSize)),
                        with: .color(FullScreenCanvasChrome.maskTintColor)
                    )
                }
                for stroke in maskState.strokes {
                    drawStroke(stroke, in: &layer, size: canvasSize, minEdge: minEdge)
                }
                if !activeStrokePoints.isEmpty {
                    let preview = MaskStroke(
                        points: activeStrokePoints,
                        normalizedLineWidth: normalizedBrushSize,
                        isEraser: activeTool == .eraser
                    )
                    drawStroke(preview, in: &layer, size: canvasSize, minEdge: minEdge)
                }
            }
        }
    }

    private func drawStroke(
        _ stroke: MaskStroke,
        in context: inout GraphicsContext,
        size: CGSize,
        minEdge: CGFloat
    ) {
        guard let first = stroke.points.first else { return }
        let width = max(4, stroke.normalizedLineWidth * minEdge)
        let shouldPaint = maskState.isInverted ? stroke.isEraser : !stroke.isEraser
        let style = StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)

        var path = Path()
        let start = CGPoint(x: first.x * size.width, y: first.y * size.height)
        if stroke.points.count == 1 {
            path.addEllipse(in: CGRect(x: start.x - width / 2, y: start.y - width / 2, width: width, height: width))
            context.blendMode = shouldPaint ? .normal : .destinationOut
            context.fill(path, with: .color(FullScreenCanvasChrome.maskTintColor))
            return
        }

        path.move(to: start)
        for pt in stroke.points.dropFirst() {
            path.addLine(to: CGPoint(x: pt.x * size.width, y: pt.y * size.height))
        }
        context.blendMode = shouldPaint ? .normal : .destinationOut
        context.stroke(path, with: .color(FullScreenCanvasChrome.maskTintColor), style: style)
    }

    private var bottomToolPod: some View {
        FullScreenCanvasChrome.ToolPod {
            HStack(spacing: 10) {
                FullScreenCanvasChrome.UndoRedoActions(
                    canUndo: maskState.canUndo,
                    canRedo: maskState.canRedo,
                    onUndo: {
                        maskState.undo()
                        hasEditedMask = true
                    },
                    onRedo: {
                        maskState.redo()
                        hasEditedMask = true
                    }
                )

                Picker("工具", selection: $activeTool) {
                    Text("画笔").tag(Tool.brush)
                    Text("橡皮").tag(Tool.eraser)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier(AccessibilityID.VibeMask.toolPicker)
            }

            FullScreenCanvasChrome.BrushSizeSlider(
                value: $normalizedBrushSize,
                range: 0.03...0.24
            )

            Toggle("裁剪至遮罩区域", isOn: $cropToMask)
                .font(.subheadline)
                .padding(.horizontal, 4)
                .accessibilityIdentifier(AccessibilityID.VibeMask.cropToMaskToggle)
        }
    }

    private func commitMask() {
        let shouldCrop = cropToMask
        if !hasEditedMask, !maskState.hasPaintedRegion, let initialMaskData, !initialMaskData.isEmpty {
            onCommit(initialMaskData, nil, shouldCrop)
            dismiss()
            return
        }
        guard maskState.hasPaintedRegion else {
            onCommit(nil, nil, shouldCrop)
            dismiss()
            return
        }
        isRenderingMask = true
        let snapshot = maskState
        let targetSize = Self.proportionalMaskSize(
            sourceWidth: cachedDimensions.width,
            sourceHeight: cachedDimensions.height
        )

        Task {
            let rendered = await InpaintMaskState.renderMaskPNGAsync(
                for: snapshot,
                width: targetSize.width,
                height: targetSize.height
            )
            isRenderingMask = false
            onCommit(rendered, rendered != nil ? snapshot : nil, shouldCrop)
            dismiss()
        }
    }
}

#if DEBUG
    #Preview("浅色") {
        VibeMaskEditorView(
            sourceImageData: Data(),
            initialCropToMask: true,
            onCommit: { _, _, _ in }
        )
        .preferredColorScheme(.light)
    }

    #Preview("深色") {
        VibeMaskEditorView(
            sourceImageData: Data(),
            initialCropToMask: true,
            onCommit: { _, _, _ in }
        )
        .preferredColorScheme(.dark)
    }
#endif
