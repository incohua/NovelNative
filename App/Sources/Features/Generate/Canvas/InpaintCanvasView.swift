import NovelCore
import SwiftUI

/// 全屏局部重绘蒙版涂抹与 Focused Inpainting 画布（B3）：
/// 基于原生 `UIScrollView` 支持双指捏合缩放与双指平移，单指专属涂抹与聚焦框选，互不劫持。
struct InpaintCanvasView: View {
    @Bindable var model: GenerateModel
    let sourceImageData: Data
    private let cachedImageAspectRatio: Double
    private let cachedSourceDimensions: (width: Int, height: Int)

    @State private var maskState: InpaintMaskState
    @State private var activeTool: MaskDrawingToolMode = .brush
    @State private var normalizedBrushSize = 0.09
    @State private var strength: Double
    @State private var isMaskVisible = true
    @State private var resetZoomTrigger = 0

    /// Focused Inpainting 归一化选区矩形（`0...1`），`nil` 时为常规整图局部重绘。
    @State private var focusSelectionRect: CGRect?
    @State private var minContextRatio = 0.25

    @State private var isCommittingMask = false
    @State private var commitTask: Task<Void, Never>?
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
        .onDisappear {
            commitTask?.cancel()
            commitTask = nil
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("关闭", systemImage: AppSymbols.close, action: cancelInpaint)
                .disabled(isCommittingMask)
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
            .menuOrder(.fixed)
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
        MaskDrawingCanvasRepresentable(
            sourceImageData: sourceImageData,
            aspectRatio: imageAspectRatio,
            maskState: maskState,
            isMaskVisible: isMaskVisible,
            activeTool: activeTool,
            normalizedBrushSize: normalizedBrushSize,
            resetZoomTrigger: resetZoomTrigger,
            focusedPlan: activeFocusedPlanPreview,
            focusSourceDimensions: cachedSourceDimensions,
            focusMinContextRatio: minContextRatio,
            showEmptyFocusSelectionFill: !maskState.hasPaintedRegion,
            onCommitStroke: { stroke in
                maskState.appendStroke(stroke)
            },
            onFocusSelectionChanged: { rect in
                focusSelectionRect = rect
            }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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

                Picker("工具", selection: $activeTool.animation(controlAnimation)) {
                    Text("画笔").tag(MaskDrawingToolMode.brush)
                    Text("橡皮").tag(MaskDrawingToolMode.eraser)
                    Text("聚焦框").tag(MaskDrawingToolMode.focusBox)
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
                .frame(height: 32)
                .contentShape(.capsule.inset(by: -6))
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
                        .accessibilityLabel("聚焦上下文范围")
                    Text(minContextRatio, format: .percent.precision(.fractionLength(0)))
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                        .foregroundStyle(.white)
                        .frame(width: 38, alignment: .trailing)
                }
                .padding(.horizontal, 4)
                .transition(.opacity)
            } else {
                FullScreenCanvasChrome.BrushSizeSlider(
                    value: $normalizedBrushSize,
                    range: 0.02...0.22
                )
                .transition(.opacity)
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
        guard !isCommittingMask else { return }
        commitTask?.cancel()
        commitTask = nil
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

        commitTask?.cancel()
        commitTask = Task { @MainActor in
            defer {
                isCommittingMask = false
                commitTask = nil
            }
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
                    guard !Task.isCancelled else { return }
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
            guard !Task.isCancelled else { return }
            model.commitInpaintSession(
                sourceImageData: capturedSource,
                maskState: capturedMask,
                strength: capturedStrength,
                preRenderedMaskPNG: maskPNG,
                preAlignedSourceData: alignedSource,
                focusedContext: nil
            )
            dismiss()
        }
    }
}

#if DEBUG
    #Preview {
        InpaintCanvasView(model: GenerateModel.preview(), sourceImageData: Data())
    }
#endif
