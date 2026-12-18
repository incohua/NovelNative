import Nuke
import SwiftUI
import UIKit

/// 遮罩涂抹画布的交互工具模式（共享于局部重绘 `InpaintCanvasView` 与 Vibe 区域遮罩 `VibeMaskEditorView`）。
enum MaskDrawingToolMode: Equatable {
    case brush
    case eraser
    case focusBox
}

/// 纯 UIKit 高性能遮罩涂抹、聚焦框选与双指缩放容器（`UIScrollView`）：
/// - 底层静态 `UIImageView` 经 Nuke 单次加载，涂抹全程零 SwiftUI 重建；
/// - 已提交蒙版缓存为离屏位图，仅在抬笔/撤销/重做/反选/清空时更新；
/// - 活跃笔触采用矢量 `CAShapeLayer`（画笔）或轻量增量叠层（橡皮），聚焦框采用矢量 `CAShapeLayer`，5× 放大依然锐利；
/// - 专用单指绘制手势在多指落指、捏合缩放或双指平移介入时立即取消并回滚未提交草稿，彻底消灭双指缩放首指误点与幽灵笔触；
/// - 完整支持旋转/分屏后的 `needsRefitAtMinimumZoom` 自动复位。
struct MaskDrawingCanvasRepresentable: UIViewRepresentable {
    let sourceImageData: Data
    var initialMaskData: Data? = nil
    var showInitialMaskPreview: Bool = false
    let aspectRatio: Double
    let maskState: InpaintMaskState
    let isMaskVisible: Bool
    let activeTool: MaskDrawingToolMode
    let normalizedBrushSize: Double
    let resetZoomTrigger: Int
    var focusedPlan: FocusedInpaintPlan? = nil
    var focusSourceDimensions: (width: Int, height: Int)? = nil
    var focusMinContextRatio: Double = 0.25
    var showEmptyFocusSelectionFill: Bool = false
    let onCommitStroke: (MaskStroke) -> Void
    var onFocusSelectionChanged: ((CGRect) -> Void)? = nil

    func makeUIView(context: Context) -> MaskDrawingCanvasView {
        let view = MaskDrawingCanvasView()
        applyState(to: view, isInitial: true)
        return view
    }

    func updateUIView(_ uiView: MaskDrawingCanvasView, context: Context) {
        applyState(to: uiView, isInitial: false)
    }

    private func applyState(to view: MaskDrawingCanvasView, isInitial: Bool) {
        view.onCommitStroke = onCommitStroke
        view.onFocusSelectionChanged = onFocusSelectionChanged
        view.activeTool = activeTool
        view.normalizedBrushSize = normalizedBrushSize
        view.updateAspectRatio(aspectRatio)
        view.loadSourceImageIfNeeded(data: sourceImageData)
        view.updateInitialMaskPreview(data: showInitialMaskPreview ? initialMaskData : nil)
        view.focusSourceDimensions = focusSourceDimensions
        view.focusMinContextRatio = focusMinContextRatio
        view.updateMaskState(maskState, isVisible: isMaskVisible)
        view.updateFocusedPlan(focusedPlan, showEmptySelectionFill: showEmptyFocusSelectionFill)
        if !isInitial {
            view.handleResetZoomTrigger(resetZoomTrigger)
        } else {
            view.syncInitialResetZoomTrigger(resetZoomTrigger)
        }
    }
}

final class MaskDrawingCanvasView: UIScrollView, UIScrollViewDelegate {
    var activeTool: MaskDrawingToolMode = .brush {
        didSet {
            if activeTool != oldValue {
                cancelInProgressDrawing()
            }
        }
    }
    var normalizedBrushSize: Double = 0.09
    var focusSourceDimensions: (width: Int, height: Int)?
    var focusMinContextRatio: Double = 0.25
    var onCommitStroke: ((MaskStroke) -> Void)?
    var onFocusSelectionChanged: ((CGRect) -> Void)?

    private let canvasContainerView: UIView = {
        let view = UIView()
        view.backgroundColor = .clear
        view.clipsToBounds = true
        view.layer.cornerRadius = FullScreenCanvasChrome.canvasCornerRadius
        view.layer.cornerCurve = .continuous
        view.layer.borderWidth = 1
        view.layer.borderColor = UIColor.white.withAlphaComponent(0.22).cgColor
        return view
    }()

    private let sourceImageView: UIImageView = {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        view.clipsToBounds = true
        view.isUserInteractionEnabled = false
        return view
    }()

    private let initialMaskImageView: UIImageView = {
        let view = UIImageView()
        view.contentMode = .scaleAspectFill
        view.clipsToBounds = true
        view.alpha = 0.35
        view.isHidden = true
        view.isUserInteractionEnabled = false
        return view
    }()

    private let maskOverlayView = MaskOverlayRenderView()
    private let focusOverlayView = FocusedRegionOverlayView()

    private var aspectRatio: Double = 1.0
    private var lastBoundsSize: CGSize = .zero
    private var needsRefitAtMinimumZoom = false
    private var lastResetTrigger = 0

    private var loadedSourceFingerprint: String?
    private var sourceImageTask: ImageTask?
    private var sourceLoadTask: Task<Void, Never>?

    private var loadedInitialMaskFingerprint: String?
    private var initialMaskTask: ImageTask?
    private var initialMaskLoadTask: Task<Void, Never>?

    private var currentMaskState = InpaintMaskState()
    private var isMaskVisible = true
    private var currentFocusedPlan: FocusedInpaintPlan?
    private var showEmptyFocusFill = false

    private var activeStrokePoints: [CGPoint] = []
    private var focusDragAnchor: CGPoint?
    private var activeFocusRect: CGRect?
    private var lastCanvasPixelBounds: CGSize = .zero

    private lazy var drawingGesture: SingleFingerCanvasGestureRecognizer = {
        let recognizer = SingleFingerCanvasGestureRecognizer(
            target: self,
            action: #selector(handleDrawingGesture(_:))
        )
        recognizer.delegate = self
        return recognizer
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        minimumZoomScale = 1.0
        maximumZoomScale = 5.0
        bouncesZoom = true
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        topEdgeEffect.isHidden = true
        bottomEdgeEffect.isHidden = true
        leftEdgeEffect.isHidden = true
        rightEdgeEffect.isHidden = true
        backgroundColor = .clear
        delaysContentTouches = false
        canCancelContentTouches = true
        panGestureRecognizer.minimumNumberOfTouches = 2
        delegate = self

        addSubview(canvasContainerView)
        canvasContainerView.addSubview(sourceImageView)
        canvasContainerView.addSubview(initialMaskImageView)
        canvasContainerView.addSubview(maskOverlayView)
        canvasContainerView.addSubview(focusOverlayView)
        canvasContainerView.addGestureRecognizer(drawingGesture)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    deinit {
        sourceImageTask?.cancel()
        sourceLoadTask?.cancel()
        initialMaskTask?.cancel()
        initialMaskLoadTask?.cancel()
    }

    var isZoomed: Bool {
        zoomScale > minimumZoomScale + 0.01
    }

    func syncInitialResetZoomTrigger(_ trigger: Int) {
        lastResetTrigger = trigger
    }

    func handleResetZoomTrigger(_ trigger: Int) {
        guard trigger != lastResetTrigger else { return }
        lastResetTrigger = trigger
        cancelInProgressDrawing()
        if zoomScale != minimumZoomScale {
            setZoomScale(minimumZoomScale, animated: true)
        } else if needsRefitAtMinimumZoom {
            needsRefitAtMinimumZoom = false
            layoutTargetToFitBounds()
        }
    }

    func updateAspectRatio(_ newRatio: Double) {
        let safe = max(newRatio, 0.05)
        guard abs(safe - aspectRatio) > 0.001 else { return }
        aspectRatio = safe
        if !isZoomed {
            layoutTargetToFitBounds()
        } else {
            needsRefitAtMinimumZoom = true
        }
    }

    func loadSourceImageIfNeeded(data: Data) {
        guard !data.isEmpty else {
            loadedSourceFingerprint = nil
            sourceImageView.image = nil
            return
        }
        let fingerprint = DataImageView.fingerprint(for: data)
        guard fingerprint != loadedSourceFingerprint else { return }
        loadedSourceFingerprint = fingerprint
        sourceImageTask?.cancel()
        sourceLoadTask?.cancel()

        let request = DataImageView.makeRequest(
            data: data,
            maxPixelSize: GalleryImagePipeline.defaultFullImageMaxPixelSize
        )
        if let cached = GalleryImagePipeline.shared.cache[request] {
            sourceImageView.image = cached.image
            return
        }

        let task = GalleryImagePipeline.shared.imageTask(with: request)
        sourceImageTask = task
        sourceLoadTask = Task { [weak self] in
            do {
                let image = try await task.image
                guard !Task.isCancelled, let self, self.loadedSourceFingerprint == fingerprint else { return }
                self.sourceImageView.image = image
            } catch {
                // 已取消或解码失败
            }
        }
    }

    func updateInitialMaskPreview(data: Data?) {
        guard let data, !data.isEmpty else {
            initialMaskTask?.cancel()
            initialMaskLoadTask?.cancel()
            loadedInitialMaskFingerprint = nil
            initialMaskImageView.image = nil
            initialMaskImageView.isHidden = true
            return
        }
        initialMaskImageView.isHidden = !isMaskVisible
        let fingerprint = DataImageView.fingerprint(for: data)
        guard fingerprint != loadedInitialMaskFingerprint else { return }
        loadedInitialMaskFingerprint = fingerprint
        initialMaskTask?.cancel()
        initialMaskLoadTask?.cancel()

        let request = DataImageView.makeRequest(data: data, maxPixelSize: 1_024)
        if let cached = GalleryImagePipeline.shared.cache[request] {
            initialMaskImageView.image = cached.image
            return
        }

        let task = GalleryImagePipeline.shared.imageTask(with: request)
        initialMaskTask = task
        initialMaskLoadTask = Task { [weak self] in
            do {
                let image = try await task.image
                guard !Task.isCancelled, let self, self.loadedInitialMaskFingerprint == fingerprint else { return }
                self.initialMaskImageView.image = image
            } catch {
                // 已取消或解码失败
            }
        }
    }

    func updateMaskState(_ newState: InpaintMaskState, isVisible: Bool) {
        let visibilityChanged = isMaskVisible != isVisible
        let stateChanged = currentMaskState != newState
        isMaskVisible = isVisible
        currentMaskState = newState
        maskOverlayView.isHidden = !isVisible
        initialMaskImageView.isHidden = !isVisible || loadedInitialMaskFingerprint == nil
        if stateChanged || visibilityChanged {
            maskOverlayView.updateCommittedState(newState)
        }
    }

    func updateFocusedPlan(_ plan: FocusedInpaintPlan?, showEmptySelectionFill: Bool) {
        let planChanged = currentFocusedPlan != plan
        let fillChanged = showEmptyFocusFill != showEmptySelectionFill
        guard planChanged || fillChanged else { return }
        currentFocusedPlan = plan
        showEmptyFocusFill = showEmptySelectionFill
        focusOverlayView.update(plan: plan, showEmptySelectionFill: showEmptySelectionFill)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != lastBoundsSize {
            lastBoundsSize = bounds.size
            if !isZoomed {
                needsRefitAtMinimumZoom = false
                layoutTargetToFitBounds()
            } else {
                needsRefitAtMinimumZoom = true
                centerZoomTarget()
            }
        }
    }

    // MARK: - UIScrollViewDelegate

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        canvasContainerView
    }

    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        cancelInProgressDrawing()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        cancelInProgressDrawing()
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerZoomTarget()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        if needsRefitAtMinimumZoom,
            abs(scale - minimumZoomScale) < 0.001,
            abs(zoomScale - minimumZoomScale) < 0.001,
            canvasContainerView.transform == .identity
        {
            needsRefitAtMinimumZoom = false
            layoutTargetToFitBounds()
        } else {
            centerZoomTarget()
        }
    }

    // MARK: - 布局

    private func centerZoomTarget() {
        let offsetX = max((bounds.width - contentSize.width) * 0.5, 0)
        let offsetY = max((bounds.height - contentSize.height) * 0.5, 0)
        canvasContainerView.center = CGPoint(
            x: contentSize.width * 0.5 + offsetX,
            y: contentSize.height * 0.5 + offsetY
        )
    }

    private func layoutTargetToFitBounds() {
        guard bounds.width > 1, bounds.height > 1 else { return }
        let boundsAspect = Double(bounds.width / bounds.height)
        let fittedSize: CGSize
        if aspectRatio > boundsAspect {
            fittedSize = CGSize(width: bounds.width, height: bounds.width / CGFloat(aspectRatio))
        } else {
            fittedSize = CGSize(width: bounds.height * CGFloat(aspectRatio), height: bounds.height)
        }
        canvasContainerView.frame = CGRect(origin: .zero, size: fittedSize)
        contentSize = fittedSize
        let childFrame = CGRect(origin: .zero, size: fittedSize)
        sourceImageView.frame = childFrame
        initialMaskImageView.frame = childFrame
        maskOverlayView.frame = childFrame
        focusOverlayView.frame = childFrame
        centerZoomTarget()

        if fittedSize != lastCanvasPixelBounds {
            lastCanvasPixelBounds = fittedSize
            maskOverlayView.rebuildCommittedBitmapIfNeeded()
            focusOverlayView.relayoutPaths()
        }
    }

    // MARK: - 单指绘制与聚焦框手势处理

    @objc private func handleDrawingGesture(_ recognizer: SingleFingerCanvasGestureRecognizer) {
        let size = canvasContainerView.bounds.size
        guard size.width > 1, size.height > 1 else { return }

        switch recognizer.state {
        case .began:
            let location = recognizer.location(in: canvasContainerView)
            let normalized = normalizedPoint(from: location, in: size)
            if activeTool == .focusBox {
                focusDragAnchor = normalized
                activeFocusRect = nil
            } else {
                activeStrokePoints = [normalized]
                maskOverlayView.beginActiveStroke(
                    initialPoint: normalized,
                    normalizedLineWidth: normalizedBrushSize,
                    isEraser: activeTool == .eraser
                )
            }

        case .changed:
            let location = recognizer.location(in: canvasContainerView)
            let normalized = normalizedPoint(from: location, in: size)
            if activeTool == .focusBox {
                guard let anchor = focusDragAnchor else { return }
                let minX = min(anchor.x, normalized.x)
                let minY = min(anchor.y, normalized.y)
                let width = abs(normalized.x - anchor.x)
                let height = abs(normalized.y - anchor.y)
                if width >= 0.04 && height >= 0.04 {
                    let rect = CGRect(x: minX, y: minY, width: width, height: height)
                    activeFocusRect = rect
                    if let dims = focusSourceDimensions {
                        let livePlan = FocusedInpaintProcessor.makePlan(
                            sourceWidth: dims.width,
                            sourceHeight: dims.height,
                            normalizedSelection: rect,
                            minContextRatio: focusMinContextRatio
                        )
                        focusOverlayView.update(plan: livePlan, showEmptySelectionFill: showEmptyFocusFill)
                    }
                }
            } else {
                if let last = activeStrokePoints.last {
                    let dx = normalized.x - last.x
                    let dy = normalized.y - last.y
                    if dx * dx + dy * dy < 0.000016 {
                        return
                    }
                }
                activeStrokePoints.append(normalized)
                maskOverlayView.appendActiveStrokePoint(normalized)
            }

        case .ended:
            if activeTool == .focusBox {
                let committedRect = activeFocusRect
                focusDragAnchor = nil
                activeFocusRect = nil
                if let committedRect {
                    onFocusSelectionChanged?(committedRect)
                } else {
                    focusOverlayView.update(plan: currentFocusedPlan, showEmptySelectionFill: showEmptyFocusFill)
                }
                return
            }
            guard !activeStrokePoints.isEmpty else {
                maskOverlayView.cancelActiveStroke()
                return
            }
            let committed = MaskStroke(
                points: activeStrokePoints,
                normalizedLineWidth: normalizedBrushSize,
                isEraser: activeTool == .eraser
            )
            activeStrokePoints.removeAll(keepingCapacity: true)
            maskOverlayView.clearActiveStrokeAfterCommit()
            onCommitStroke?(committed)

        case .cancelled, .failed:
            cancelInProgressDrawing()

        default:
            break
        }
    }

    private func cancelInProgressDrawing() {
        let hadActiveFocusDrag = focusDragAnchor != nil || activeFocusRect != nil
        focusDragAnchor = nil
        activeFocusRect = nil
        if hadActiveFocusDrag {
            focusOverlayView.update(plan: currentFocusedPlan, showEmptySelectionFill: showEmptyFocusFill)
        }
        if !activeStrokePoints.isEmpty {
            activeStrokePoints.removeAll(keepingCapacity: true)
        }
        maskOverlayView.cancelActiveStroke()
    }

    private func normalizedPoint(from location: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(
            x: min(max(location.x / size.width, 0.0), 1.0),
            y: min(max(location.y / size.height, 0.0), 1.0)
        )
    }
}

extension MaskDrawingCanvasView: UIGestureRecognizerDelegate {
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // 允许双指捏合 / 双指平移第一时间介入并触发单指绘制取消回滚
        if gestureRecognizer === drawingGesture,
            otherGestureRecognizer === pinchGestureRecognizer
                || otherGestureRecognizer === panGestureRecognizer
        {
            return true
        }
        return false
    }
}

// MARK: - 专用单指涂抹手势识别器（杜绝双指缩放首指误落脏点与幽灵笔触）

private final class SingleFingerCanvasGestureRecognizer: UIGestureRecognizer {
    private var trackedTouch: UITouch?
    private var initialLocation: CGPoint = .zero
    private var pendingBeginWorkItem: Task<Void, Never>?
    private var hasEnteredBegan = false

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        let activeTouches =
            event.allTouches?.filter {
                $0.phase != .ended && $0.phase != .cancelled
            } ?? touches

        // 只要检测到超过一根手指，立即中止/拒绝识别，把控制权 100% 让给 UIScrollView 双指缩放/平移
        if activeTouches.count > 1 || trackedTouch != nil {
            abortToMultiTouch()
            return
        }

        guard let first = touches.first else {
            state = .failed
            return
        }
        trackedTouch = first
        initialLocation = first.location(in: view)
        hasEnteredBegan = false

        // 35ms 极短双指缓冲窗口：单指移动 > 4pt 或抬起会立刻触发，双指先后落指则无闪烁直接放弃
        pendingBeginWorkItem?.cancel()
        pendingBeginWorkItem = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(35))
            guard let self, !Task.isCancelled, self.trackedTouch != nil, !self.hasEnteredBegan,
                self.state == .possible
            else {
                return
            }
            self.hasEnteredBegan = true
            self.state = .began
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        let activeTouches =
            event.allTouches?.filter {
                $0.phase != .ended && $0.phase != .cancelled
            } ?? touches
        if activeTouches.count > 1 {
            abortToMultiTouch()
            return
        }
        guard let trackedTouch, touches.contains(trackedTouch) else { return }

        if !hasEnteredBegan {
            let current = trackedTouch.location(in: view)
            let dx = current.x - initialLocation.x
            let dy = current.y - initialLocation.y
            if dx * dx + dy * dy >= 16 {
                pendingBeginWorkItem?.cancel()
                pendingBeginWorkItem = nil
                hasEnteredBegan = true
                state = .began
            }
        } else if state == .began || state == .changed {
            state = .changed
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        guard let trackedTouch, touches.contains(trackedTouch) else { return }
        pendingBeginWorkItem?.cancel()
        pendingBeginWorkItem = nil
        if !hasEnteredBegan {
            // 单指轻点落圆点：补发 .began 再进入 .ended
            hasEnteredBegan = true
            state = .began
        }
        state = .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        abortToMultiTouch()
    }

    override func reset() {
        super.reset()
        pendingBeginWorkItem?.cancel()
        pendingBeginWorkItem = nil
        trackedTouch = nil
        hasEnteredBegan = false
    }

    override func location(in view: UIView?) -> CGPoint {
        if let trackedTouch {
            return trackedTouch.location(in: view)
        }
        return super.location(in: view)
    }

    private func abortToMultiTouch() {
        pendingBeginWorkItem?.cancel()
        pendingBeginWorkItem = nil
        trackedTouch = nil
        if hasEnteredBegan || state == .began || state == .changed {
            state = .cancelled
        } else {
            state = .failed
        }
    }
}

// MARK: - 离屏已提交位图 + 矢量活跃笔触叠层

private final class MaskOverlayRenderView: UIView {
    private let tintUIColor = UIColor(FullScreenCanvasChrome.maskTintColor)
    private let committedImageView: UIImageView = {
        let view = UIImageView()
        view.contentMode = .scaleToFill
        view.isUserInteractionEnabled = false
        return view
    }()

    /// 画笔正向涂抹时采用矢量 `CAShapeLayer`，5× 放大保持锐利且每帧 O(1)。
    private let activeBrushLayer: CAShapeLayer = {
        let layer = CAShapeLayer()
        layer.fillColor = UIColor.clear.cgColor
        layer.lineCap = .round
        layer.lineJoin = .round
        return layer
    }()

    /// 活跃橡皮擦实时挖空视图（仅橡皮拖动期间显示，叠加已提交位图 + 单条 `.clear` 路径）。
    private let liveEraserView = LiveEraserPreviewView()

    private var committedState = InpaintMaskState()
    private var committedBitmap: CGImage?
    private var activePoints: [CGPoint] = []
    private var activeNormalizedWidth: Double = 0.09
    private var activeErasesPreview = false
    private var activeBrushPath: CGMutablePath?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        alpha = FullScreenCanvasChrome.maskOverlayOpacity
        layer.allowsGroupOpacity = true

        addSubview(committedImageView)
        layer.addSublayer(activeBrushLayer)
        liveEraserView.isHidden = true
        addSubview(liveEraserView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        committedImageView.frame = bounds
        liveEraserView.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        activeBrushLayer.frame = bounds
        CATransaction.commit()
    }

    func updateCommittedState(_ state: InpaintMaskState) {
        committedState = state
        rebuildCommittedBitmapIfNeeded()
    }

    func rebuildCommittedBitmapIfNeeded() {
        guard bounds.width > 1, bounds.height > 1 else { return }
        let bitmap = renderCommittedBitmap(state: committedState, logicalSize: bounds.size)
        committedBitmap = bitmap
        committedImageView.image = bitmap.map { UIImage(cgImage: $0) }
        committedImageView.isHidden = false
        liveEraserView.isHidden = true
    }

    func beginActiveStroke(initialPoint: CGPoint, normalizedLineWidth: Double, isEraser: Bool) {
        activePoints = [initialPoint]
        activeNormalizedWidth = normalizedLineWidth
        activeErasesPreview = committedState.isInverted ? !isEraser : isEraser

        if activeErasesPreview {
            committedImageView.isHidden = true
            activeBrushLayer.path = nil
            liveEraserView.isHidden = false
            liveEraserView.configure(
                committedBitmap: committedBitmap,
                points: activePoints,
                normalizedLineWidth: normalizedLineWidth
            )
        } else {
            liveEraserView.isHidden = true
            committedImageView.isHidden = false
            let minEdge = min(bounds.width, bounds.height)
            let lineWidth = max(4.0, CGFloat(normalizedLineWidth) * minEdge)
            let pt = CGPoint(x: initialPoint.x * bounds.width, y: initialPoint.y * bounds.height)
            let path = CGMutablePath()
            path.move(to: pt)
            path.addLine(to: pt)
            activeBrushPath = path

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            activeBrushLayer.strokeColor = tintUIColor.cgColor
            activeBrushLayer.lineWidth = lineWidth
            activeBrushLayer.path = path
            CATransaction.commit()
        }
    }

    func appendActiveStrokePoint(_ point: CGPoint) {
        activePoints.append(point)
        if activeErasesPreview {
            liveEraserView.updatePoints(activePoints)
        } else if let path = activeBrushPath {
            let pt = CGPoint(x: point.x * bounds.width, y: point.y * bounds.height)
            path.addLine(to: pt)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            activeBrushLayer.path = path
            CATransaction.commit()
        }
    }

    func clearActiveStrokeAfterCommit() {
        activePoints.removeAll(keepingCapacity: true)
        activeBrushPath = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        activeBrushLayer.path = nil
        CATransaction.commit()
        liveEraserView.isHidden = true
        committedImageView.isHidden = false
    }

    func cancelActiveStroke() {
        clearActiveStrokeAfterCommit()
    }

    private func renderCommittedBitmap(state: InpaintMaskState, logicalSize: CGSize) -> CGImage? {
        if !state.isInverted && state.strokes.isEmpty {
            return nil
        }
        let maxSide: CGFloat = 1_024
        let scale = min(traitCollection.displayScale > 0 ? traitCollection.displayScale : 2.0, 2.0)
        let rawW = logicalSize.width * scale
        let rawH = logicalSize.height * scale
        let clampRatio = max(rawW, rawH) > maxSide ? (maxSide / max(rawW, rawH)) : 1.0
        let pixelW = max(2, Int((rawW * clampRatio).rounded()))
        let pixelH = max(2, Int((rawH * clampRatio).rounded()))

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard
            let ctx = CGContext(
                data: nil,
                width: pixelW,
                height: pixelH,
                bitsPerComponent: 8,
                bytesPerRow: pixelW * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            )
        else {
            return nil
        }

        ctx.translateBy(x: 0, y: CGFloat(pixelH))
        ctx.scaleBy(x: 1, y: -1)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        let cgTint = tintUIColor.cgColor
        if state.isInverted {
            ctx.setFillColor(cgTint)
            ctx.fill(CGRect(x: 0, y: 0, width: pixelW, height: pixelH))
        }

        let minEdge = Double(min(pixelW, pixelH))
        let w = CGFloat(pixelW)
        let h = CGFloat(pixelH)

        for stroke in state.strokes {
            guard let first = stroke.points.first else { continue }
            let width = max(4.0, CGFloat(stroke.normalizedLineWidth * minEdge))
            let erasesPreview = state.isInverted ? !stroke.isEraser : stroke.isEraser
            ctx.setBlendMode(erasesPreview ? .clear : .normal)
            ctx.setFillColor(cgTint)
            ctx.setStrokeColor(cgTint)
            ctx.setLineWidth(width)

            let start = CGPoint(x: first.x * w, y: first.y * h)
            if stroke.points.count == 1 {
                let r = width * 0.5
                ctx.fillEllipse(in: CGRect(x: start.x - r, y: start.y - r, width: width, height: width))
            } else {
                ctx.beginPath()
                ctx.move(to: start)
                for pt in stroke.points.dropFirst() {
                    ctx.addLine(to: CGPoint(x: pt.x * w, y: pt.y * h))
                }
                ctx.strokePath()
            }
        }
        return ctx.makeImage()
    }
}

private final class LiveEraserPreviewView: UIView {
    private var committedBitmap: CGImage?
    private var points: [CGPoint] = []
    private var normalizedLineWidth: Double = 0.09

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    func configure(committedBitmap: CGImage?, points: [CGPoint], normalizedLineWidth: Double) {
        self.committedBitmap = committedBitmap
        self.points = points
        self.normalizedLineWidth = normalizedLineWidth
        setNeedsDisplay()
    }

    func updatePoints(_ points: [CGPoint]) {
        self.points = points
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), bounds.width > 1, bounds.height > 1 else { return }
        ctx.clear(rect)
        if let bitmap = committedBitmap {
            ctx.saveGState()
            ctx.translateBy(x: 0, y: bounds.height)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(bitmap, in: bounds)
            ctx.restoreGState()
        }
        guard let first = points.first else { return }
        let minEdge = min(bounds.width, bounds.height)
        let width = max(4.0, CGFloat(normalizedLineWidth) * minEdge)
        ctx.setBlendMode(.clear)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setLineWidth(width)

        let start = CGPoint(x: first.x * bounds.width, y: first.y * bounds.height)
        if points.count == 1 {
            let r = width * 0.5
            ctx.fillEllipse(in: CGRect(x: start.x - r, y: start.y - r, width: width, height: width))
        } else {
            ctx.beginPath()
            ctx.move(to: start)
            for pt in points.dropFirst() {
                ctx.addLine(to: CGPoint(x: pt.x * bounds.width, y: pt.y * bounds.height))
            }
            ctx.strokePath()
        }
    }
}

// MARK: - Focused Inpainting 矢量选区叠层（CAShapeLayer，零重绘开销）

private final class FocusedRegionOverlayView: UIView {
    private let outerDimLayer = CAShapeLayer()
    private let contextBandLayer = CAShapeLayer()
    private let cropStrokeLayer = CAShapeLayer()
    private let selectionFillLayer = CAShapeLayer()
    private let selectionStrokeLayer = CAShapeLayer()

    private var currentPlan: FocusedInpaintPlan?
    private var showEmptySelectionFill = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear

        outerDimLayer.fillRule = .evenOdd
        outerDimLayer.fillColor = UIColor.black.withAlphaComponent(0.45).cgColor

        contextBandLayer.fillRule = .evenOdd
        contextBandLayer.fillColor = UIColor.systemRed.withAlphaComponent(0.22).cgColor

        cropStrokeLayer.fillColor = UIColor.clear.cgColor
        cropStrokeLayer.strokeColor = UIColor.systemRed.withAlphaComponent(0.75).cgColor
        cropStrokeLayer.lineWidth = 1.5

        selectionFillLayer.fillColor = UIColor.systemBlue.withAlphaComponent(0.18).cgColor

        selectionStrokeLayer.fillColor = UIColor.clear.cgColor
        selectionStrokeLayer.strokeColor = UIColor.systemBlue.withAlphaComponent(0.95).cgColor
        selectionStrokeLayer.lineWidth = 2.0

        layer.addSublayer(outerDimLayer)
        layer.addSublayer(contextBandLayer)
        layer.addSublayer(cropStrokeLayer)
        layer.addSublayer(selectionFillLayer)
        layer.addSublayer(selectionStrokeLayer)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        relayoutPaths()
    }

    func update(plan: FocusedInpaintPlan?, showEmptySelectionFill: Bool) {
        self.currentPlan = plan
        self.showEmptySelectionFill = showEmptySelectionFill
        isHidden = plan == nil
        relayoutPaths()
    }

    func relayoutPaths() {
        guard let plan = currentPlan, bounds.width > 1, bounds.height > 1 else {
            return
        }
        let w = bounds.width
        let h = bounds.height
        let cropRect = CGRect(
            x: plan.cropNormalizedRect.minX * w,
            y: plan.cropNormalizedRect.minY * h,
            width: plan.cropNormalizedRect.width * w,
            height: plan.cropNormalizedRect.height * h
        )
        let selRect = CGRect(
            x: plan.selectionNormalizedRect.minX * w,
            y: plan.selectionNormalizedRect.minY * h,
            width: plan.selectionNormalizedRect.width * w,
            height: plan.selectionNormalizedRect.height * h
        )

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let outer = UIBezierPath(rect: bounds)
        outer.append(UIBezierPath(rect: cropRect))
        outerDimLayer.path = outer.cgPath

        let band = UIBezierPath(rect: cropRect)
        band.append(UIBezierPath(rect: selRect))
        contextBandLayer.path = band.cgPath

        cropStrokeLayer.path = UIBezierPath(rect: cropRect).cgPath
        selectionFillLayer.path = showEmptySelectionFill ? UIBezierPath(rect: selRect).cgPath : nil
        selectionStrokeLayer.path = UIBezierPath(rect: selRect).cgPath

        CATransaction.commit()
    }
}
