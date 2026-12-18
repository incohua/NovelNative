import UIKit

/// 可复用的原生 `UIScrollView` 图像缩放容器，供 `ZoomableImageView` 与 `GalleryViewerPageCell` 共享：
/// 支持双指锚点缩放、双击指哪放哪、1x 态原生透传外层横向分页与下拉退出手势，以及同 `UIImageView` 原位高清升级。
final class ZoomableScrollContainerView: UIScrollView, UIScrollViewDelegate {
    let imageView: UIImageView = {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        view.clipsToBounds = true
        view.isUserInteractionEnabled = true
        return view
    }()

    var onSingleTap: (() -> Void)?
    var onSwipeUp: (() -> Void)?
    var onZoomStateChanged: ((Bool) -> Void)?
    var usesDarkCheckerboard = true

    private var lastBoundsSize: CGSize = .zero
    private var lastReportedZoomed = false
    private var needsRefitAtMinimumZoom = false
    private var didTriggerSwipeUp = false
    private let swipeUpDelegate = SwipeUpGestureDelegate()

    private lazy var swipeUpGesture: UIPanGestureRecognizer = {
        let recognizer = UIPanGestureRecognizer(
            target: self,
            action: #selector(handleSwipeUpPan(_:))
        )
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = swipeUpDelegate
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
        delegate = self
        addSubview(imageView)

        swipeUpDelegate.owner = self
        addGestureRecognizer(swipeUpGesture)

        let doubleTap = UITapGestureRecognizer(
            target: self,
            action: #selector(handleDoubleTap(_:))
        )
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(
            target: self,
            action: #selector(handleSingleTap)
        )
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        addGestureRecognizer(singleTap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    var isZoomed: Bool {
        zoomScale > minimumZoomScale + 0.01
    }

    func setImage(_ image: UIImage?, resetZoom: Bool) {
        if resetZoom && zoomScale != minimumZoomScale {
            zoomScale = minimumZoomScale
            reportZoomStateIfNeeded()
        }
        imageView.image = image
        updateTransparencyCheckerboard(for: image)
        if !isZoomed {
            layoutImageToFitBounds()
        }
    }

    /// 将当前展示的缩略图原位升级为高清图：1x 态平滑对齐 fit frame，已放大态保留用户当前缩放比例与焦点位置。
    func replaceImagePreservingZoom(_ image: UIImage?) {
        let hadImage = imageView.image != nil
        imageView.image = image
        updateTransparencyCheckerboard(for: image)
        if !hadImage || !isZoomed {
            layoutImageToFitBounds()
        }
    }

    private var transparencyCheckTask: Task<Void, Never>?
    private var transparencyCheckGeneration: UInt64 = 0

    private func updateTransparencyCheckerboard(for image: UIImage?) {
        transparencyCheckTask?.cancel()
        transparencyCheckTask = nil
        transparencyCheckGeneration &+= 1
        let generation = transparencyCheckGeneration

        guard let image, let cgImage = image.cgImage else {
            imageView.backgroundColor = .clear
            return
        }
        // 无 alpha 通道的图像 O(1) 直接跳过，不触发任何绘制或任务派发
        switch cgImage.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            imageView.backgroundColor = .clear
            return
        default:
            break
        }

        let key = ImageTransparencyDetector.cacheKey(for: image) ?? "\(ObjectIdentifier(cgImage).hashValue)"
        if let cached = ImageTransparencyDetector.cachedTransparency(for: key) {
            applyCheckerboardBackground(hasAlpha: cached)
            return
        }

        imageView.backgroundColor = .clear
        transparencyCheckTask = Task { @MainActor [weak self] in
            let hasAlpha = await ImageTransparencyDetector.detectMeaningfulTransparency(
                in: cgImage,
                cacheKey: key
            )
            guard !Task.isCancelled, let self, self.transparencyCheckGeneration == generation else { return }
            self.applyCheckerboardBackground(hasAlpha: hasAlpha)
        }
    }

    private func applyCheckerboardBackground(hasAlpha: Bool) {
        guard hasAlpha else {
            imageView.backgroundColor = .clear
            return
        }
        imageView.backgroundColor =
            usesDarkCheckerboard
            ? TransparencyCheckerboardPattern.darkLightboxColor
            : TransparencyCheckerboardPattern.adaptiveColor
    }

    func resetZoom(animated: Bool = false) {
        if zoomScale != minimumZoomScale {
            setZoomScale(minimumZoomScale, animated: animated)
        }
        if !animated && needsRefitAtMinimumZoom {
            needsRefitAtMinimumZoom = false
            layoutImageToFitBounds()
        }
        reportZoomStateIfNeeded()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != lastBoundsSize {
            lastBoundsSize = bounds.size
            if !isZoomed {
                needsRefitAtMinimumZoom = false
                layoutImageToFitBounds()
            } else {
                needsRefitAtMinimumZoom = true
                centerImageView()
            }
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView.image != nil ? imageView : nil
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerImageView()
        reportZoomStateIfNeeded()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        if needsRefitAtMinimumZoom,
            abs(scale - minimumZoomScale) < 0.001,
            abs(zoomScale - minimumZoomScale) < 0.001,
            imageView.transform == .identity
        {
            needsRefitAtMinimumZoom = false
            layoutImageToFitBounds()
        } else {
            centerImageView()
        }
        reportZoomStateIfNeeded()
    }

    func centerImageView() {
        let offsetX = max((bounds.width - contentSize.width) * 0.5, 0)
        let offsetY = max((bounds.height - contentSize.height) * 0.5, 0)
        imageView.center = CGPoint(
            x: contentSize.width * 0.5 + offsetX,
            y: contentSize.height * 0.5 + offsetY
        )
    }

    private func layoutImageToFitBounds() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        guard let image = imageView.image, image.size.width > 0, image.size.height > 0 else {
            imageView.frame = bounds
            contentSize = bounds.size
            return
        }

        let widthScale = bounds.width / image.size.width
        let heightScale = bounds.height / image.size.height
        let fitScale = min(widthScale, heightScale)
        let fittedSize = CGSize(
            width: image.size.width * fitScale,
            height: image.size.height * fitScale
        )
        imageView.frame = CGRect(origin: .zero, size: fittedSize)
        contentSize = fittedSize
        centerImageView()
    }

    private func reportZoomStateIfNeeded() {
        let zoomed = isZoomed
        guard zoomed != lastReportedZoomed else { return }
        lastReportedZoomed = zoomed
        onZoomStateChanged?(zoomed)
    }

    @objc private func handleSingleTap() {
        onSingleTap?()
    }

    @objc private func handleSwipeUpPan(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            didTriggerSwipeUp = false
            evaluateSwipeUpTrigger(recognizer)
        case .changed:
            evaluateSwipeUpTrigger(recognizer)
        case .ended:
            evaluateSwipeUpTrigger(recognizer)
            didTriggerSwipeUp = false
        case .cancelled, .failed:
            didTriggerSwipeUp = false
        default:
            break
        }
    }

    fileprivate func canBeginSwipeUp(_ recognizer: UIPanGestureRecognizer) -> Bool {
        guard onSwipeUp != nil else { return false }
        if let pinch = pinchGestureRecognizer,
            pinch.state == .began || pinch.state == .changed
        {
            return false
        }
        return Self.shouldBeginSwipeUp(
            isZoomed: isZoomed,
            velocity: recognizer.velocity(in: self),
            translation: recognizer.translation(in: self)
        )
    }

    private func evaluateSwipeUpTrigger(_ recognizer: UIPanGestureRecognizer) {
        guard !didTriggerSwipeUp, !isZoomed else { return }
        let translation = recognizer.translation(in: self)
        let velocity = recognizer.velocity(in: self)
        guard Self.hasReachedSwipeUpThreshold(translation: translation, velocity: velocity) else {
            return
        }
        didTriggerSwipeUp = true
        onSwipeUp?()
    }

    /// 判定 `1x` 态上滑手势是否允许启动：严格排除已放大态、向下拖拽（留给 `.zoom` 跟手退出）与横向/斜向滑动（留给多图翻页）。
    static func shouldBeginSwipeUp(
        isZoomed: Bool,
        velocity: CGPoint,
        translation: CGPoint
    ) -> Bool {
        guard !isZoomed else { return false }
        guard velocity.y <= 0 else { return false }
        let dx = abs(translation.x)
        let dy = abs(translation.y)
        if dx > 0 || dy > 0 {
            return translation.y < 0 && dy > dx * 1.35
        }
        let vx = abs(velocity.x)
        let vy = abs(velocity.y)
        return velocity.y < -40 && vy > vx * 1.35
    }

    /// 判定上滑位移或轻拂速度是否达到呼出半屏详情的阈值。
    static func hasReachedSwipeUpThreshold(
        translation: CGPoint,
        velocity: CGPoint
    ) -> Bool {
        guard translation.y < 0 else { return false }
        let dx = abs(translation.x)
        let dy = abs(translation.y)
        guard dy > dx else { return false }
        return translation.y <= -36 || (translation.y <= -16 && velocity.y <= -450)
    }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
        guard imageView.image != nil else { return }
        if isZoomed {
            setZoomScale(minimumZoomScale, animated: true)
            return
        }

        let targetScale: CGFloat = 2.5
        let tapPoint = recognizer.location(in: imageView)
        let zoomWidth = bounds.width / targetScale
        let zoomHeight = bounds.height / targetScale
        let zoomRect = CGRect(
            x: tapPoint.x - zoomWidth / 2.0,
            y: tapPoint.y - zoomHeight / 2.0,
            width: zoomWidth,
            height: zoomHeight
        )
        zoom(to: zoomRect, animated: true)
    }
}

/// 独立手势代理：仅作用于 `swipeUpGesture`，避免覆写 `UIScrollView` 自身内部手势代理链。
private final class SwipeUpGestureDelegate: NSObject, UIGestureRecognizerDelegate {
    weak var owner: ZoomableScrollContainerView?

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let owner, let pan = gestureRecognizer as? UIPanGestureRecognizer else {
            return false
        }
        return owner.canBeginSwipeUp(pan)
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }
}

#if DEBUG
    import SwiftUI

    private struct ZoomableScrollContainerPreviewView: UIViewRepresentable {
        let usesDarkCheckerboard: Bool

        func makeUIView(context: Context) -> ZoomableScrollContainerView {
            let container = ZoomableScrollContainerView()
            container.usesDarkCheckerboard = usesDarkCheckerboard
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 320))
            let sample = renderer.image { ctx in
                UIColor.systemIndigo.withAlphaComponent(0.75).setFill()
                ctx.fill(CGRect(x: 32, y: 32, width: 176, height: 256))
            }
            container.setImage(sample, resetZoom: true)
            return container
        }

        func updateUIView(_ uiView: ZoomableScrollContainerView, context: Context) {
            uiView.usesDarkCheckerboard = usesDarkCheckerboard
        }
    }

    #Preview("浅色") {
        ZoomableScrollContainerPreviewView(usesDarkCheckerboard: false)
            .preferredColorScheme(.light)
    }

    #Preview("深色") {
        ZoomableScrollContainerPreviewView(usesDarkCheckerboard: true)
            .background(Color.black)
            .preferredColorScheme(.dark)
    }
#endif
