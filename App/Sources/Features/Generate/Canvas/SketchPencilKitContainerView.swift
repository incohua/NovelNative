import Nuke
import PencilKit
import SwiftUI
import UIKit

/// 涂鸦画布的原生 UIKit `PKCanvasView` 控制器：
/// - 统一管理 `PKToolPicker` 显隐与动态遮挡高度（`toolPickerFramesObscuredDidChange`），消除 iPad 底部 108pt 死留白；
/// - 管理撤销/重做、缩放复位以及零主线程阻塞的 `PKDrawing` 字节快照导出。
@MainActor
final class PencilKitCanvasController: NSObject, PKToolPickerObserver, PKCanvasViewDelegate {
    weak var containerView: SketchPencilKitContainerView?
    let toolPicker = PKToolPicker()

    var onDrawingStateChanged: ((Bool, Bool, Bool) -> Void)?
    var onToolPickerBottomInsetChanged: ((CGFloat) -> Void)?

    private weak var observedCanvasView: PKCanvasView?
    private var lastAppliedVisibility: Bool?
    private var lastReportedBottomInset: CGFloat = 0
    private var visibilityTask: Task<Void, Never>?

    var hasStrokes: Bool {
        !(containerView?.canvasView.drawing.strokes.isEmpty ?? true)
    }

    var canUndo: Bool {
        containerView?.canvasView.undoManager?.canUndo ?? false
    }

    var canRedo: Bool {
        containerView?.canvasView.undoManager?.canRedo ?? false
    }

    var isZoomed: Bool {
        containerView?.isZoomed ?? false
    }

    func undo() {
        containerView?.canvasView.undoManager?.undo()
        notifyDrawingState()
    }

    func redo() {
        containerView?.canvasView.undoManager?.redo()
        notifyDrawingState()
    }

    func clear() {
        containerView?.canvasView.drawing = PKDrawing()
        notifyDrawingState()
    }

    func resetZoom() {
        containerView?.resetZoom(animated: true)
    }

    func attach(to container: SketchPencilKitContainerView) {
        containerView = container
        container.canvasView.delegate = self
    }

    func detach() {
        visibilityTask?.cancel()
        visibilityTask = nil
        if let canvas = observedCanvasView {
            toolPicker.removeObserver(canvas)
            toolPicker.removeObserver(self)
            toolPicker.setVisible(false, forFirstResponder: canvas)
            if canvas.isFirstResponder {
                canvas.resignFirstResponder()
            }
        }
        observedCanvasView = nil
        lastAppliedVisibility = nil
    }

    /// 异步调度 `PKToolPicker` 显隐与第一响应者切换，避免在 `updateUIView` 期间同步重入 SwiftUI `AttributeGraph`。
    func scheduleToolPickerVisible(_ visible: Bool) {
        if lastAppliedVisibility == visible {
            if !visible {
                return
            }
            if let canvasView = containerView?.canvasView, canvasView.window != nil, canvasView.isFirstResponder {
                return
            }
        }
        visibilityTask?.cancel()
        visibilityTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard !Task.isCancelled, let self else { return }
            self.setToolPickerVisible(visible)
            self.visibilityTask = nil
        }
    }

    func setToolPickerVisible(_ visible: Bool) {
        guard let canvasView = containerView?.canvasView else { return }
        if visible {
            if observedCanvasView !== canvasView {
                if let previous = observedCanvasView {
                    toolPicker.removeObserver(previous)
                }
                toolPicker.addObserver(canvasView)
                toolPicker.addObserver(self)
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
            reportToolPickerObscuredInset()
        } else {
            if lastAppliedVisibility != false || canvasView.isFirstResponder {
                toolPicker.setVisible(false, forFirstResponder: canvasView)
                if canvasView.isFirstResponder {
                    canvasView.resignFirstResponder()
                }
                lastAppliedVisibility = false
            }
            updateBottomInsetIfNeeded(0)
        }
    }

    /// 捕获轻量可跨线程传递的 `PKDrawing` 序列化字节与未缩放基线尺寸，将 4× 光栅化移入 `@concurrent` 后台线程执行。
    func snapshotDrawingDataForExport() -> (drawingData: Data, canvasBounds: CGRect)? {
        guard let containerView else { return nil }
        let baseBounds = containerView.baseCanvasBounds
        guard baseBounds.width > 1, baseBounds.height > 1 else { return nil }
        return (containerView.canvasView.drawing.dataRepresentation(), baseBounds)
    }

    // MARK: - PKCanvasViewDelegate & UIScrollViewDelegate

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        notifyDrawingState()
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        containerView?.syncBackgroundLayerWithCanvas()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        containerView?.syncBackgroundLayerWithCanvas()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        containerView?.handleZoomDidEnd()
    }

    // MARK: - PKToolPickerObserver

    func toolPickerFramesObscuredDidChange(_ toolPicker: PKToolPicker) {
        reportToolPickerObscuredInset()
    }

    func toolPickerVisibilityDidChange(_ toolPicker: PKToolPicker) {
        reportToolPickerObscuredInset()
    }

    func reportToolPickerObscuredInset() {
        guard lastAppliedVisibility == true,
            let container = containerView,
            let window = container.window
        else {
            updateBottomInsetIfNeeded(0)
            return
        }
        // 在不随 SwiftUI bottom padding 移动的稳定窗口坐标系测量停靠工具栏高度，彻底消除负反馈震荡。
        let obscuredInWindow = toolPicker.frameObscured(in: window)
        if obscuredInWindow.isNull || obscuredInWindow.isEmpty {
            updateBottomInsetIfNeeded(0)
        } else {
            let safeBottomY = window.bounds.maxY - window.safeAreaInsets.bottom
            let inset = max(0, safeBottomY - obscuredInWindow.minY)
            updateBottomInsetIfNeeded(min(inset, 140))
        }
    }

    private func updateBottomInsetIfNeeded(_ inset: CGFloat) {
        let rounded = inset.rounded()
        guard abs(rounded - lastReportedBottomInset) >= 2 else { return }
        lastReportedBottomInset = rounded
        Task { @MainActor [weak self] in
            self?.onToolPickerBottomInsetChanged?(rounded)
        }
    }

    private func notifyDrawingState() {
        onDrawingStateChanged?(hasStrokes, canUndo, canRedo)
    }
}

/// 原生 UIKit `PKCanvasView` + 缩放联动底图容器：
/// - `PKCanvasView` 本身开启 `1.0...4.0` 原生双指缩放与平移；
/// - 底图 / 画纸作为独立底层兄弟视图与 `canvasView.contentOffset` / `zoomScale` 逐帧锁步对齐，不依赖任何私有子视图结构；
/// - 模式切往扩图再切回时由 SwiftUI 常驻保活，笔迹与撤销栈 100% 保留。
final class SketchPencilKitContainerView: UIView {
    let canvasView: PKCanvasView = {
        let canvas = PKCanvasView()
        canvas.drawingPolicy = .anyInput
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.minimumZoomScale = 1.0
        canvas.maximumZoomScale = 4.0
        canvas.bouncesZoom = true
        canvas.showsHorizontalScrollIndicator = false
        canvas.showsVerticalScrollIndicator = false
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.topEdgeEffect.isHidden = true
        canvas.bottomEdgeEffect.isHidden = true
        canvas.leftEdgeEffect.isHidden = true
        canvas.rightEdgeEffect.isHidden = true
        return canvas
    }()

    private let backgroundCanvasView: UIView = {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = UIColor(FullScreenCanvasChrome.blankSketchPaperColor)
        return view
    }()

    private let backgroundImageView: UIImageView = {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        view.clipsToBounds = true
        view.isUserInteractionEnabled = false
        return view
    }()

    private var aspectRatio: Double = 1.0
    private var lastBoundsSize: CGSize = .zero
    private(set) var baseCanvasBounds: CGRect = .zero
    private var needsRefitAtMinimumZoom = false

    private var loadedSourceFingerprint: String?
    private var imageTask: ImageTask?
    private var loadTask: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = true
        layer.cornerRadius = FullScreenCanvasChrome.canvasCornerRadius
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        layer.borderColor = UIColor.white.withAlphaComponent(0.22).cgColor

        backgroundCanvasView.addSubview(backgroundImageView)
        addSubview(backgroundCanvasView)
        addSubview(canvasView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    deinit {
        imageTask?.cancel()
        loadTask?.cancel()
    }

    var isZoomed: Bool {
        canvasView.zoomScale > canvasView.minimumZoomScale + 0.01
    }

    func updateAspectRatio(_ newRatio: Double) {
        let safe = max(newRatio, 0.05)
        guard abs(safe - aspectRatio) > 0.001 else { return }
        aspectRatio = safe
        if !isZoomed {
            layoutCanvasToFitBounds()
        } else {
            needsRefitAtMinimumZoom = true
        }
    }

    func loadSourceImageIfNeeded(data: Data?) {
        guard let data, !data.isEmpty else {
            loadedSourceFingerprint = nil
            backgroundImageView.image = nil
            backgroundCanvasView.backgroundColor = UIColor(FullScreenCanvasChrome.blankSketchPaperColor)
            return
        }
        backgroundCanvasView.backgroundColor = .clear
        let fingerprint = DataImageView.fingerprint(for: data)
        guard fingerprint != loadedSourceFingerprint else { return }
        loadedSourceFingerprint = fingerprint
        imageTask?.cancel()
        loadTask?.cancel()

        let request = DataImageView.makeRequest(
            data: data,
            maxPixelSize: GalleryImagePipeline.defaultFullImageMaxPixelSize
        )
        if let cached = GalleryImagePipeline.shared.cache[request] {
            backgroundImageView.image = cached.image
            return
        }

        let task = GalleryImagePipeline.shared.imageTask(with: request)
        imageTask = task
        loadTask = Task { [weak self] in
            do {
                let image = try await task.image
                guard !Task.isCancelled, let self, self.loadedSourceFingerprint == fingerprint else { return }
                self.backgroundImageView.image = image
            } catch {
                // 已取消或解码失败
            }
        }
    }

    func resetZoom(animated: Bool) {
        if canvasView.zoomScale != canvasView.minimumZoomScale {
            canvasView.setZoomScale(canvasView.minimumZoomScale, animated: animated)
        }
        if !animated && needsRefitAtMinimumZoom {
            needsRefitAtMinimumZoom = false
            layoutCanvasToFitBounds()
        }
        syncBackgroundLayerWithCanvas()
    }

    func handleZoomDidEnd() {
        if !isZoomed && needsRefitAtMinimumZoom {
            needsRefitAtMinimumZoom = false
            layoutCanvasToFitBounds()
        } else {
            syncBackgroundLayerWithCanvas()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != lastBoundsSize {
            lastBoundsSize = bounds.size
            if !isZoomed {
                needsRefitAtMinimumZoom = false
                layoutCanvasToFitBounds()
            } else {
                needsRefitAtMinimumZoom = true
                canvasView.frame = bounds
                syncBackgroundLayerWithCanvas()
            }
        }
    }

    func syncBackgroundLayerWithCanvas() {
        guard baseCanvasBounds.width > 1, baseCanvasBounds.height > 1 else { return }
        let zoom = max(canvasView.zoomScale, 1.0)
        let scaledSize = CGSize(
            width: baseCanvasBounds.width * zoom,
            height: baseCanvasBounds.height * zoom
        )
        let insetX = max((bounds.width - scaledSize.width) * 0.5, 0)
        let insetY = max((bounds.height - scaledSize.height) * 0.5, 0)
        let targetInset = UIEdgeInsets(top: insetY, left: insetX, bottom: insetY, right: insetX)
        if canvasView.contentInset != targetInset {
            canvasView.contentInset = targetInset
        }
        let origin = CGPoint(
            x: -canvasView.contentOffset.x,
            y: -canvasView.contentOffset.y
        )
        backgroundCanvasView.frame = CGRect(origin: origin, size: scaledSize)
        backgroundImageView.frame = backgroundCanvasView.bounds
    }

    private func layoutCanvasToFitBounds() {
        guard bounds.width > 1, bounds.height > 1 else { return }
        canvasView.frame = bounds
        let fittedSize = bounds.size
        baseCanvasBounds = CGRect(origin: .zero, size: fittedSize)
        canvasView.contentSize = fittedSize
        canvasView.contentInset = .zero
        canvasView.contentOffset = .zero
        syncBackgroundLayerWithCanvas()
    }
}

struct SketchPencilKitRepresentable: UIViewRepresentable {
    let controller: PencilKitCanvasController
    let sourceImageData: Data?
    let aspectRatio: Double
    let isToolPickerVisible: Bool
    let onDrawingStateChanged: (Bool, Bool, Bool) -> Void
    let onToolPickerBottomInsetChanged: (CGFloat) -> Void

    func makeUIView(context: Context) -> SketchPencilKitContainerView {
        let container = SketchPencilKitContainerView()
        controller.onDrawingStateChanged = onDrawingStateChanged
        controller.onToolPickerBottomInsetChanged = onToolPickerBottomInsetChanged
        controller.attach(to: container)
        container.updateAspectRatio(aspectRatio)
        container.loadSourceImageIfNeeded(data: sourceImageData)

        controller.scheduleToolPickerVisible(isToolPickerVisible)
        return container
    }

    func updateUIView(_ uiView: SketchPencilKitContainerView, context: Context) {
        controller.onDrawingStateChanged = onDrawingStateChanged
        controller.onToolPickerBottomInsetChanged = onToolPickerBottomInsetChanged
        controller.attach(to: uiView)
        uiView.updateAspectRatio(aspectRatio)
        uiView.loadSourceImageIfNeeded(data: sourceImageData)
        controller.scheduleToolPickerVisible(isToolPickerVisible)
    }

    static func dismantleUIView(_ uiView: SketchPencilKitContainerView, coordinator: ()) {
        uiView.canvasView.delegate = nil
    }
}
