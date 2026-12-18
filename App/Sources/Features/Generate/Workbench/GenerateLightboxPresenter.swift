import SwiftUI
import UIKit

/// 登记生成页画布或双配方对比槽位 A/B 的真实源 `UIView`，供 UIKit `UIViewController.Transition.zoom` 精准几何缩放。
@MainActor
final class GenerateLightboxTransitionRegistry {
    private final class WeakViewBox {
        weak var view: UIView?
        init(_ view: UIView) { self.view = view }
    }

    static let singleStageKey = "generate-stage-single"
    static func comparisonSlotKey(for index: Int) -> String {
        "generate-stage-compare-\(index)"
    }

    private var anchors: [String: WeakViewBox] = [:]

    func register(_ view: UIView, for key: String) {
        anchors[key] = WeakViewBox(view)
    }

    func unregister(_ view: UIView, for key: String) {
        if anchors[key]?.view === view {
            anchors.removeValue(forKey: key)
        }
    }

    func sourceView(for key: String) -> UIView? {
        if let view = anchors[key]?.view, view.window != nil {
            return view
        }
        if let fallback = anchors[Self.singleStageKey]?.view, fallback.window != nil {
            return fallback
        }
        return nil
    }
}

/// 零布局开销的透明锚点视图：挂在画布卡片或对比单侧卡上，把真实 `UIView` 登记到 `GenerateLightboxTransitionRegistry`。
struct ZoomTransitionSourceAnchor: UIViewRepresentable {
    let key: String
    let registry: GenerateLightboxTransitionRegistry

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.configure(key: key, registry: registry)
        return view
    }

    func updateUIView(_ uiView: AnchorView, context: Context) {
        uiView.configure(key: key, registry: registry)
    }

    static func dismantleUIView(_ uiView: AnchorView, coordinator: ()) {
        uiView.unregister()
    }

    final class AnchorView: UIView {
        private var currentKey: String?
        private weak var registry: GenerateLightboxTransitionRegistry?

        func configure(key: String, registry: GenerateLightboxTransitionRegistry) {
            if currentKey != key || self.registry !== registry {
                unregister()
                self.currentKey = key
                self.registry = registry
            }
            registry.register(self, for: key)
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil, let currentKey, let registry {
                registry.register(self, for: currentKey)
            }
        }

        func unregister() {
            if let currentKey, let registry {
                registry.unregister(self, for: currentKey)
            }
            currentKey = nil
        }
    }
}

/// 灯箱会话与 UIKit Zoom 转场宿主之间的轻量共享桥接（零 `@Observable` 刷新开销）。
@MainActor
final class GenerateLightboxSessionBridge {
    var isZoomed = false
    var currentImageFrameInView: ((UIView) -> CGRect?)?
    var onChromeVisibilityChanged: ((Bool, Bool) -> Void)?
    var currentSlotKey: () -> String = { GenerateLightboxTransitionRegistry.singleStageKey }
}

/// 基于 UIKit `UIViewController.Transition.zoom` 的生成页全屏灯箱呈现器：
/// - 支持 `interactiveDismissShouldBegin = { !bridge.isZoomed }`，彻底消除放大看细节下拉被系统退场劫持；
/// - 支持 `alignmentRectProvider` 与双配方对比 A/B 独立 sourceView 精准几何缩放；
/// - 原生管理 `prefersStatusBarHidden` 与 `.fade` 过渡，隐藏 Chrome 时同步隐藏顶部状态栏；
/// - 退场彻底结束后才派发 `onDismiss`，杜绝灯箱关闭后同帧拉起重绘/涂鸦/超分被 UIKit 吞弹。
struct GenerateLightboxPresenter<Content: View>: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let registry: GenerateLightboxTransitionRegistry
    let bridge: GenerateLightboxSessionBridge
    let onDismiss: () -> Void
    let content: () -> Content

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIViewController(context: Context) -> PresenterHostViewController {
        PresenterHostViewController()
    }

    func updateUIViewController(_ uiViewController: PresenterHostViewController, context: Context) {
        let coordinator = context.coordinator
        coordinator.onDismiss = onDismiss
        coordinator.latestContent = content
        coordinator.isPresentedBinding = $isPresented
        coordinator.bridge = bridge
        coordinator.registry = registry

        if isPresented {
            if let existing = coordinator.presentedController {
                existing.rootView = content()
                return
            }
            guard uiViewController.view.window != nil else {
                coordinator.resetBindingAsync()
                return
            }
            if let blocker = uiViewController.presentedViewController {
                if blocker.isBeingDismissed || blocker.isBeingPresented {
                    coordinator.schedulePresentAfterTransition(from: uiViewController)
                } else {
                    coordinator.resetBindingAsync()
                }
                return
            }
            coordinator.presentLightbox(from: uiViewController)
        } else {
            coordinator.cancelRetry()
            if let existing = coordinator.presentedController {
                coordinator.presentedController = nil
                if existing.presentingViewController != nil && !existing.isBeingDismissed {
                    existing.dismiss(animated: true) { [weak coordinator] in
                        coordinator?.fireDismissCallbackIfNeeded()
                    }
                }
            }
        }
    }

    static func dismantleUIViewController(
        _ uiViewController: PresenterHostViewController,
        coordinator: Coordinator
    ) {
        coordinator.tearDown()
    }

    final class PresenterHostViewController: UIViewController {
        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
        }
    }

    @MainActor
    final class Coordinator {
        weak var presentedController: GenerateLightboxHostingController<Content>?
        weak var bridge: GenerateLightboxSessionBridge?
        weak var registry: GenerateLightboxTransitionRegistry?
        var isPresentedBinding: Binding<Bool>?
        var latestContent: (() -> Content)?
        var onDismiss: (() -> Void)?
        private var didFireDismiss = false
        private var retryTask: Task<Void, Never>?

        func presentLightbox(from presenter: UIViewController) {
            cancelRetry()
            guard presentedController == nil,
                presenter.presentedViewController == nil,
                presenter.view.window != nil,
                let bridge,
                let registry,
                let latestContent
            else {
                resetBindingAsync()
                return
            }

            didFireDismiss = false
            let host = GenerateLightboxHostingController(
                rootView: latestContent(),
                bridge: bridge,
                onDidDismiss: { [weak self] in
                    self?.handleDismissed()
                }
            )
            bridge.onChromeVisibilityChanged = { [weak host] visible, animated in
                host?.setChromeVisible(visible, animated: animated)
            }

            let zoomOptions = UIViewController.Transition.ZoomOptions()
            zoomOptions.dimmingColor = UIColor.black.withAlphaComponent(0.92)
            zoomOptions.interactiveDismissShouldBegin = { [weak bridge] context in
                guard let bridge else { return context.willBegin }
                return context.willBegin && !bridge.isZoomed
            }
            zoomOptions.alignmentRectProvider = { [weak bridge] context in
                guard let rect = bridge?.currentImageFrameInView?(context.zoomedViewController.view),
                    !rect.isEmpty
                else {
                    return nil
                }
                return rect
            }
            host.preferredTransition = .zoom(options: zoomOptions) { [weak registry, weak bridge] _ in
                guard let registry, let bridge else { return nil }
                return registry.sourceView(for: bridge.currentSlotKey())
            }

            presentedController = host
            presenter.present(host, animated: true)
        }

        func schedulePresentAfterTransition(from presenter: UIViewController) {
            guard retryTask == nil else { return }
            retryTask = ModalPresentationCoordinator.scheduleAfterDismissal { [weak self, weak presenter] in
                guard let self else { return }
                self.retryTask = nil
                guard let presenter, self.isPresentedBinding?.wrappedValue == true else { return }
                self.presentLightbox(from: presenter)
            }
        }

        func cancelRetry() {
            retryTask?.cancel()
            retryTask = nil
        }

        func resetBindingAsync() {
            cancelRetry()
            guard let binding = isPresentedBinding, binding.wrappedValue else { return }
            Task { @MainActor in
                if binding.wrappedValue {
                    binding.wrappedValue = false
                }
            }
        }

        func handleDismissed() {
            presentedController = nil
            bridge?.onChromeVisibilityChanged = nil
            if let binding = isPresentedBinding, binding.wrappedValue {
                binding.wrappedValue = false
            }
            fireDismissCallbackIfNeeded()
        }

        func fireDismissCallbackIfNeeded() {
            guard !didFireDismiss else { return }
            didFireDismiss = true
            onDismiss?()
        }

        func tearDown() {
            cancelRetry()
            bridge?.onChromeVisibilityChanged = nil
            presentedController = nil
        }
    }
}

final class GenerateLightboxHostingController<Content: View>: UIHostingController<Content> {
    private let bridge: GenerateLightboxSessionBridge
    private let onDidDismiss: () -> Void
    private var chromeVisible = true
    private var didNotifyDismiss = false

    override var prefersStatusBarHidden: Bool {
        !chromeVisible
    }

    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation {
        .fade
    }

    init(
        rootView: Content,
        bridge: GenerateLightboxSessionBridge,
        onDidDismiss: @escaping () -> Void
    ) {
        self.bridge = bridge
        self.onDidDismiss = onDidDismiss
        super.init(rootView: rootView)
        overrideUserInterfaceStyle = .dark
        modalPresentationStyle = .fullScreen
    }

    @available(*, unavailable)
    @MainActor @preconcurrency required dynamic init?(coder aDecoder: NSCoder) {
        nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil {
            notifyDismissIfNeeded()
        }
    }

    func setChromeVisible(_ visible: Bool, animated: Bool) {
        guard chromeVisible != visible else { return }
        chromeVisible = visible
        if animated {
            UIView.animate(withDuration: 0.2) {
                self.setNeedsStatusBarAppearanceUpdate()
            }
        } else {
            setNeedsStatusBarAppearanceUpdate()
        }
    }

    private func notifyDismissIfNeeded() {
        guard !didNotifyDismiss else { return }
        didNotifyDismiss = true
        bridge.isZoomed = false
        onDidDismiss()
    }
}
