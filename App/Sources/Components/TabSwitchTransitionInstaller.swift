import SwiftUI
import UIKit

extension AppTab {
    /// 根级四栏从左到右的固定顺序下标，用于推导切换水平微移方向。
    nonisolated var orderIndex: Int {
        switch self {
        case .generate: 0
        case .gallery: 1
        case .recipe: 2
        case .settings: 3
        }
    }
}

/// 根级 Tab 切换方向计算：向右切返回 `+1`，向左切返回 `-1`，同页返回 `0`。
nonisolated func tabSwitchDirection(from previous: AppTab, to next: AppTab) -> Int {
    let delta = next.orderIndex - previous.orderIndex
    if delta > 0 { return 1 }
    if delta < 0 { return -1 }
    return 0
}

/// 根级 Tab 切换过渡参数（纯函数，便于单测验证普通模式与 Reduce Motion 降级行为）。
nonisolated enum TabSwitchTransitionSpec {
    static let normalDuration: TimeInterval = 0.24
    static let reduceMotionDuration: TimeInterval = 0.15
    static let outgoingShiftPoints: CGFloat = 10
    static let incomingShiftPoints: CGFloat = 16

    static func duration(reduceMotion: Bool) -> TimeInterval {
        reduceMotion ? reduceMotionDuration : normalDuration
    }

    /// 离场旧页快照的目标水平位移；开启 Reduce Motion 时归零。
    static func outgoingOffsetX(direction: Int, reduceMotion: Bool) -> CGFloat {
        guard !reduceMotion, direction != 0 else { return 0 }
        return CGFloat(-direction) * outgoingShiftPoints
    }

    /// 入场新页的起始水平位移；开启 Reduce Motion 时归零。
    static func incomingStartOffsetX(direction: Int, reduceMotion: Bool) -> CGFloat {
        guard !reduceMotion, direction != 0 else { return 0 }
        return CGFloat(direction) * incomingShiftPoints
    }
}

/// 管理根级 `UITabBarController` 切换时的快照交叉淡入淡出与轻度方向微移。
///
/// 过渡层严格插入至 `toView.superview`（悬浮液态玻璃 `UITabBar` 下层），快照禁用交互且不设动画锁，
/// 保证连续快速点击多个 Tab 时可立即中断旧动画并无缝接管。
@MainActor
final class TabSwitchTransitionCoordinator {
    private struct PendingTabSnapshot {
        let view: UIView
        let frame: CGRect
        weak var sourceView: UIView?
    }

    private weak var tabBarController: UITabBarController?
    private let delegateProxy = TabBarControllerDelegateProxy()
    private weak var lastActiveView: UIView?
    private var pendingSnapshot: PendingTabSnapshot?
    private var activeAnimator: UIViewPropertyAnimator?
    private weak var activeSnapshotView: UIView?
    private weak var activeToView: UIView?
    private var transitionGeneration: UInt64 = 0
    private var pendingDeferredTask: Task<Void, Never>?

    init() {
        delegateProxy.onWillSelectTab = { [weak self] controller in
            self?.captureOutgoingSnapshot(from: controller)
        }
    }

    /// 绑定宿主 `UITabBarController`，并以透明转发代理拦截切换前时机，不破坏 SwiftUI 原生代理链。
    func attach(to tabBarController: UITabBarController) {
        if self.tabBarController !== tabBarController {
            detach()
            self.tabBarController = tabBarController
        }

        if tabBarController.delegate !== delegateProxy {
            if let existingDelegate = tabBarController.delegate, existingDelegate !== delegateProxy {
                delegateProxy.originalDelegate = existingDelegate
            }
            tabBarController.delegate = delegateProxy
        }

        if lastActiveView == nil {
            lastActiveView = tabBarController.selectedViewController?.view
        }
    }

    private func usesNativeRegularTransition(for tabBarController: UITabBarController) -> Bool {
        tabBarController.traitCollection.horizontalSizeClass == .regular
    }

    /// 解绑并恢复原 `UITabBarController.delegate`，清理残留过渡快照。
    func detach() {
        pendingDeferredTask?.cancel()
        pendingDeferredTask = nil
        cancelActiveAnimation()
        pendingSnapshot = nil

        if let tabBarController, tabBarController.delegate === delegateProxy {
            tabBarController.delegate = delegateProxy.originalDelegate
        }
        delegateProxy.originalDelegate = nil
        tabBarController = nil
        lastActiveView = nil
    }

    /// 程序化切换 Tab（如「同款生成」「去生成」「管理服务」）前预捕获当前可见页快照。
    func prepareProgrammaticTransition(from previous: AppTab, to next: AppTab) {
        guard previous != next, let tabBarController else { return }
        guard !usesNativeRegularTransition(for: tabBarController) else {
            cancelActiveAnimation()
            pendingSnapshot = nil
            lastActiveView = tabBarController.selectedViewController?.view
            return
        }
        captureOutgoingSnapshot(from: tabBarController)
    }

    /// 响应 `selectedTab` 变化，在新页就位后执行平滑交叉过渡动画。
    func performTransition(from previous: AppTab, to next: AppTab, reduceMotion: Bool) {
        let direction = tabSwitchDirection(from: previous, to: next)
        guard direction != 0 else { return }

        pendingDeferredTask?.cancel()
        pendingDeferredTask = nil
        transitionGeneration &+= 1
        let generation = transitionGeneration

        guard let tabBarController else {
            pendingSnapshot = nil
            return
        }

        guard !usesNativeRegularTransition(for: tabBarController) else {
            cancelActiveAnimation()
            pendingSnapshot = nil
            lastActiveView = tabBarController.selectedViewController?.view
            return
        }

        let sourceView = pendingSnapshot?.sourceView ?? lastActiveView
        if let toView = tabBarController.selectedViewController?.view, toView !== sourceView {
            runTransitionAnimation(
                in: tabBarController,
                toView: toView,
                direction: direction,
                reduceMotion: reduceMotion,
                generation: generation
            )
            return
        }

        // 程序化切换时 UIKit 可能在下一个主线程 tick 才更新 `selectedViewController`，短暂等待视图就位即可。
        pendingDeferredTask = Task { @MainActor [weak self] in
            for attempt in 0..<3 {
                await Task.yield()
                guard let self, !Task.isCancelled, self.transitionGeneration == generation else { return }
                guard let controller = self.tabBarController else { return }
                let currentSource = self.pendingSnapshot?.sourceView ?? self.lastActiveView
                if let toView = controller.selectedViewController?.view, toView !== currentSource {
                    self.runTransitionAnimation(
                        in: controller,
                        toView: toView,
                        direction: direction,
                        reduceMotion: reduceMotion,
                        generation: generation
                    )
                    return
                }
                if attempt == 2 {
                    // 仍为同一源视图时放弃转场并清理挂起快照，避免自我叠层重影
                    self.pendingSnapshot = nil
                    self.cancelActiveAnimation()
                    return
                }
            }
        }
    }

    private func captureOutgoingSnapshot(from tabBarController: UITabBarController) {
        guard !usesNativeRegularTransition(for: tabBarController) else {
            cancelActiveAnimation()
            pendingSnapshot = nil
            lastActiveView = tabBarController.selectedViewController?.view
            return
        }
        guard let fromView = tabBarController.selectedViewController?.view else {
            cancelActiveAnimation()
            pendingSnapshot = nil
            return
        }

        // 若上一段转场仍在播放中，先基于当前正在呈现的混合画面截屏（保持当前帧位置与透明度），
        // 再中止旧动画，防止连点切 Tab 时 `cancelActiveAnimation()` 复位引发 1 帧硬跳。
        let capturedSnapshot: UIView?
        let capturedFrame: CGRect
        if activeAnimator != nil, let containerView = fromView.superview, !containerView.bounds.isEmpty {
            let hadHiddenTabBar = tabBarController.tabBar.isHidden
            if containerView === tabBarController.view {
                tabBarController.tabBar.isHidden = true
            }
            capturedSnapshot = containerView.snapshotView(afterScreenUpdates: false)
            if containerView === tabBarController.view {
                tabBarController.tabBar.isHidden = hadHiddenTabBar
            }
            capturedFrame = containerView.bounds
        } else if fromView.bounds.width > 0, fromView.bounds.height > 0 {
            capturedSnapshot = fromView.snapshotView(afterScreenUpdates: false)
            capturedFrame = fromView.frame
        } else {
            capturedSnapshot = nil
            capturedFrame = .zero
        }

        cancelActiveAnimation()
        lastActiveView = fromView

        guard let snapshot = capturedSnapshot else {
            pendingSnapshot = nil
            return
        }
        snapshot.isUserInteractionEnabled = false
        pendingSnapshot = PendingTabSnapshot(view: snapshot, frame: capturedFrame, sourceView: fromView)
    }

    private func runTransitionAnimation(
        in tabBarController: UITabBarController,
        toView: UIView,
        direction: Int,
        reduceMotion: Bool,
        generation: UInt64
    ) {
        cancelActiveAnimation()

        let captured = pendingSnapshot
        pendingSnapshot = nil

        var snapshotView = captured?.view
        var snapshotFrame = captured?.frame ?? toView.frame

        if snapshotView == nil,
            let fallbackSource = lastActiveView,
            fallbackSource !== toView,
            fallbackSource.bounds.width > 0,
            fallbackSource.bounds.height > 0
        {
            snapshotView = fallbackSource.snapshotView(afterScreenUpdates: false)
            snapshotFrame = fallbackSource.frame
        }

        lastActiveView = toView

        guard let containerView = toView.superview else {
            toView.transform = .identity
            toView.alpha = 1
            return
        }

        if let snapshotView {
            snapshotView.isUserInteractionEnabled = false
            snapshotView.frame = snapshotFrame.isEmpty ? containerView.bounds : snapshotFrame
            snapshotView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            snapshotView.alpha = 1
            snapshotView.transform = .identity
            if containerView === tabBarController.view,
                tabBarController.tabBar.superview === containerView
            {
                containerView.insertSubview(snapshotView, belowSubview: tabBarController.tabBar)
            } else {
                containerView.insertSubview(snapshotView, aboveSubview: toView)
            }
        }

        let outgoingOffsetX = TabSwitchTransitionSpec.outgoingOffsetX(
            direction: direction,
            reduceMotion: reduceMotion
        )
        let incomingStartOffsetX = TabSwitchTransitionSpec.incomingStartOffsetX(
            direction: direction,
            reduceMotion: reduceMotion
        )
        let duration = TabSwitchTransitionSpec.duration(reduceMotion: reduceMotion)

        toView.transform =
            incomingStartOffsetX == 0
            ? .identity
            : CGAffineTransform(translationX: incomingStartOffsetX, y: 0)
        toView.alpha = 0

        let animator: UIViewPropertyAnimator =
            if reduceMotion {
                UIViewPropertyAnimator(duration: duration, curve: .easeOut)
            } else {
                UIViewPropertyAnimator(duration: duration, dampingRatio: 1.0)
            }

        animator.addAnimations {
            if let snapshotView {
                snapshotView.alpha = 0
                if outgoingOffsetX != 0 {
                    snapshotView.transform = CGAffineTransform(translationX: outgoingOffsetX, y: 0)
                }
            }
            toView.alpha = 1
            toView.transform = .identity
        }

        animator.addCompletion { [weak self, weak snapshotView, weak toView] _ in
            snapshotView?.removeFromSuperview()
            toView?.transform = .identity
            toView?.alpha = 1
            guard let self, self.transitionGeneration == generation else { return }
            self.activeAnimator = nil
            self.activeSnapshotView = nil
            self.activeToView = nil
        }

        activeAnimator = animator
        activeSnapshotView = snapshotView
        activeToView = toView
        animator.startAnimation()
    }

    private func cancelActiveAnimation() {
        if let animator = activeAnimator {
            animator.stopAnimation(true)
            activeAnimator = nil
        }
        if let snapshot = activeSnapshotView {
            snapshot.removeFromSuperview()
            activeSnapshotView = nil
        }
        if let toView = activeToView {
            toView.transform = .identity
            toView.alpha = 1
            activeToView = nil
        }
    }
}

/// 零尺寸不可交互宿主探测器：挂载在首个 Tab 内容背景中以获取宿主 `UITabBarController`。
struct TabSwitchTransitionInstaller: UIViewControllerRepresentable {
    let coordinator: TabSwitchTransitionCoordinator

    func makeUIViewController(context: Context) -> TabSwitchTransitionProbeController {
        TabSwitchTransitionProbeController(coordinator: coordinator)
    }

    func updateUIViewController(_ uiViewController: TabSwitchTransitionProbeController, context: Context) {
        uiViewController.coordinator = coordinator
        uiViewController.attachIfAvailable()
    }

    static func dismantleUIViewController(_ uiViewController: TabSwitchTransitionProbeController, coordinator: ()) {
        uiViewController.coordinator?.detach()
    }
}

final class TabSwitchTransitionProbeController: UIViewController {
    weak var coordinator: TabSwitchTransitionCoordinator?

    init(coordinator: TabSwitchTransitionCoordinator) {
        self.coordinator = coordinator
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.isHidden = true
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        attachIfAvailable()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        attachIfAvailable()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        attachIfAvailable()
    }

    func attachIfAvailable() {
        guard let tabBarController else { return }
        coordinator?.attach(to: tabBarController)
    }
}

/// 安全透明的 `UITabBarControllerDelegate` 转发代理：
/// 将全部未拦截 selector 原样转发给 SwiftUI 原代理，仅在用户即将切换到其他 Tab 时触发快照捕获。
final class TabBarControllerDelegateProxy: NSObject, UITabBarControllerDelegate {
    nonisolated(unsafe) weak var originalDelegate: (any UITabBarControllerDelegate)?
    var onWillSelectTab: ((UITabBarController) -> Void)?

    nonisolated override func responds(to aSelector: Selector!) -> Bool {
        if super.responds(to: aSelector) {
            return true
        }
        return originalDelegate?.responds(to: aSelector) ?? false
    }

    nonisolated override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if let originalDelegate, originalDelegate.responds(to: aSelector) {
            return originalDelegate
        }
        return super.forwardingTarget(for: aSelector)
    }

    func tabBarController(_ tabBarController: UITabBarController, shouldSelectTab tab: UITab) -> Bool {
        let allowed = originalDelegate?.tabBarController?(tabBarController, shouldSelectTab: tab) ?? true
        if allowed, tabBarController.selectedTab !== tab {
            onWillSelectTab?(tabBarController)
        }
        return allowed
    }

    func tabBarController(
        _ tabBarController: UITabBarController,
        shouldSelect viewController: UIViewController
    ) -> Bool {
        let allowed = originalDelegate?.tabBarController?(tabBarController, shouldSelect: viewController) ?? true
        if allowed, tabBarController.selectedViewController !== viewController {
            onWillSelectTab?(tabBarController)
        }
        return allowed
    }
}
