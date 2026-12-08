import SwiftUI
import UIKit

/// 专为重绘画布设计的原生 `UIScrollView` 双指缩放/平移容器：
/// - `panGestureRecognizer.minimumNumberOfTouches = 2`，确保双指捏合缩放与双指平移完全原生流畅；
/// - 单指触控 100% 透传给内部 SwiftUI 涂抹/框选层，杜绝单指笔触被滚动容器劫持。
struct InpaintZoomScrollView<Content: View>: UIViewRepresentable {
    var aspectRatio: Double
    var resetZoomTrigger: Int
    @ViewBuilder var content: () -> Content

    func makeCoordinator() -> Coordinator {
        Coordinator(rootView: content())
    }

    func makeUIView(context: Context) -> InpaintZoomContainerView {
        let scrollView = InpaintZoomContainerView()
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 5.0
        scrollView.bouncesZoom = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.topEdgeEffect.isHidden = true
        scrollView.bottomEdgeEffect.isHidden = true
        scrollView.leftEdgeEffect.isHidden = true
        scrollView.rightEdgeEffect.isHidden = true
        scrollView.backgroundColor = .clear
        scrollView.delaysContentTouches = false
        scrollView.canCancelContentTouches = true
        // 关键：仅双指触发平移，把单指 100% 留给画笔涂抹与聚焦框选
        scrollView.panGestureRecognizer.minimumNumberOfTouches = 2
        scrollView.delegate = context.coordinator

        guard let hostView = context.coordinator.hostingController.view else {
            return scrollView
        }
        hostView.backgroundColor = .clear
        scrollView.attachContentView(hostView, aspectRatio: aspectRatio)
        return scrollView
    }

    func updateUIView(_ uiView: InpaintZoomContainerView, context: Context) {
        context.coordinator.hostingController.rootView = content()
        uiView.updateAspectRatio(aspectRatio)
        if context.coordinator.lastResetTrigger != resetZoomTrigger {
            context.coordinator.lastResetTrigger = resetZoomTrigger
            uiView.setZoomScale(1.0, animated: true)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate {
        let hostingController: UIHostingController<Content>
        var lastResetTrigger = 0

        init(rootView: Content) {
            self.hostingController = UIHostingController(rootView: rootView)
            self.hostingController.safeAreaRegions = []
            super.init()
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            (scrollView as? InpaintZoomContainerView)?.zoomTargetView
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            (scrollView as? InpaintZoomContainerView)?.centerZoomTarget()
        }
    }
}

final class InpaintZoomContainerView: UIScrollView {
    private(set) var zoomTargetView: UIView?
    private var aspectRatio: Double = 1.0
    private var lastBoundsSize: CGSize = .zero

    func attachContentView(_ view: UIView, aspectRatio: Double) {
        self.zoomTargetView = view
        self.aspectRatio = max(aspectRatio, 0.05)
        addSubview(view)
        layoutTargetToFitBounds()
    }

    func updateAspectRatio(_ newRatio: Double) {
        let safe = max(newRatio, 0.05)
        guard abs(safe - aspectRatio) > 0.001 else { return }
        aspectRatio = safe
        if zoomScale <= 1.01 {
            layoutTargetToFitBounds()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != lastBoundsSize {
            lastBoundsSize = bounds.size
            if zoomScale <= 1.01 {
                layoutTargetToFitBounds()
            } else {
                centerZoomTarget()
            }
        }
    }

    func centerZoomTarget() {
        guard let target = zoomTargetView else { return }
        let offsetX = max((bounds.width - contentSize.width) * 0.5, 0)
        let offsetY = max((bounds.height - contentSize.height) * 0.5, 0)
        target.center = CGPoint(
            x: contentSize.width * 0.5 + offsetX,
            y: contentSize.height * 0.5 + offsetY
        )
    }

    private func layoutTargetToFitBounds() {
        guard let target = zoomTargetView, bounds.width > 1, bounds.height > 1 else { return }
        let boundsAspect = Double(bounds.width / bounds.height)
        let fittedSize: CGSize
        if aspectRatio > boundsAspect {
            fittedSize = CGSize(width: bounds.width, height: bounds.width / CGFloat(aspectRatio))
        } else {
            fittedSize = CGSize(width: bounds.height * CGFloat(aspectRatio), height: bounds.height)
        }
        target.frame = CGRect(origin: .zero, size: fittedSize)
        contentSize = fittedSize
        centerZoomTarget()
    }
}

#if DEBUG
    #Preview("浅色") {
        InpaintZoomScrollView(aspectRatio: 2.0 / 3.0, resetZoomTrigger: 0) {
            TransparencyCheckerboardView()
        }
        .padding()
        .preferredColorScheme(.light)
    }

    #Preview("深色") {
        InpaintZoomScrollView(aspectRatio: 2.0 / 3.0, resetZoomTrigger: 0) {
            TransparencyCheckerboardView()
        }
        .padding()
        .background(Color.black)
        .preferredColorScheme(.dark)
    }
#endif
