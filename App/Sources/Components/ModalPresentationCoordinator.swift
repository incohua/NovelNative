import UIKit

/// 轻量 UIKit 跨弹窗呈现协调器：
/// 在「关闭旧弹窗 / 系统选择器 → 呈现新弹窗」衔接场景下，监听真实 UIKit 视图控制器呈现链与
/// `transitionCoordinator`，等待退场动画彻底结束后再触发下一呈现动作，避免真机同帧吞弹或盲等硬编码时长。
@MainActor
enum ModalPresentationCoordinator {
    /// 查找当前最活跃窗口的根控制器（兼容多 Scene / iPad 分屏窗口）。
    static func activeRootViewController(from anchorView: UIView? = nil) -> UIViewController? {
        if let anchorView {
            var responder: UIResponder? = anchorView.next
            while let current = responder {
                if let vc = current as? UIViewController {
                    return vc.view.window?.rootViewController ?? vc
                }
                responder = current.next
            }
            if let root = anchorView.window?.rootViewController {
                return root
            }
        }
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let preferredScene =
            scenes.first(where: { $0.activationState == .foregroundActive })
            ?? scenes.first(where: { $0.activationState == .foregroundInactive })
            ?? scenes.first
        let keyWindow =
            preferredScene?.windows.first(where: \.isKeyWindow)
            ?? preferredScene?.windows.first
        return keyWindow?.rootViewController
    }

    /// 当前活跃窗口是否仍挂载任意模态控制器（含退场中、呈现中或尚未释放的 Sheet / Cover）。
    static func hasActivePresentedModal(from anchorView: UIView? = nil) -> Bool {
        activeRootViewController(from: anchorView)?.presentedViewController != nil
    }

    /// 查找指定锚点（或当前活跃窗口）下正在执行退场过渡的模态控制器。
    static func activeDismissingViewController(from anchorView: UIView? = nil) -> UIViewController? {
        guard var current = activeRootViewController(from: anchorView) else {
            return nil
        }
        while let presented = current.presentedViewController {
            if presented.isBeingDismissed {
                return presented
            }
            current = presented
        }
        return nil
    }

    /// 查找指定锚点（或当前活跃窗口）下处于模态转场中（正在退场或呈现）的控制器。
    static func activeTransitioningPresentedViewController(from anchorView: UIView? = nil) -> UIViewController? {
        guard var current = activeRootViewController(from: anchorView) else {
            return nil
        }
        while let presented = current.presentedViewController {
            if presented.isBeingDismissed || presented.isBeingPresented {
                return presented
            }
            current = presented
        }
        return nil
    }

    /// 等待指定锚点或当前活跃窗口内的退场过渡结束后再执行下一呈现动作。
    /// 若已无退场中控制器，则仅让出一个主线程调度帧以避开 SwiftUI 同帧重入冲突。
    static func waitUntilReadyToPresent(
        from anchorView: UIView? = nil,
        maxWait: Duration = .milliseconds(500)
    ) async {
        let deadline = ContinuousClock.now + maxWait

        while !Task.isCancelled {
            guard let transitioning = activeTransitioningPresentedViewController(from: anchorView) else {
                break
            }
            if ContinuousClock.now >= deadline {
                break
            }
            if let coordinator = transitioning.transitionCoordinator {
                await waitForTransitionCoordinator(coordinator, deadline: deadline)
            } else {
                try? await Task.sleep(for: .milliseconds(25))
            }
        }

        // 让出一个主线程调度周期，确保 UIKit 彻底清理 presentedViewController 引用后再触发 SwiftUI 呈现
        await Task.yield()
    }

    /// 便捷调度：返回一个可取消的 `Task`，待旧弹窗退场稳定后执行 `action`。
    @discardableResult
    static func scheduleAfterDismissal(
        from anchorView: UIView? = nil,
        maxWait: Duration = .milliseconds(500),
        action: @escaping @MainActor () -> Void
    ) -> Task<Void, Never> {
        Task { @MainActor in
            await waitUntilReadyToPresent(from: anchorView, maxWait: maxWait)
            guard !Task.isCancelled else { return }
            action()
        }
    }

    private static func waitForTransitionCoordinator(
        _ coordinator: any UIViewControllerTransitionCoordinator,
        deadline: ContinuousClock.Instant
    ) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var didResume = false
            let resumeOnce: @MainActor () -> Void = {
                guard !didResume else { return }
                didResume = true
                continuation.resume()
            }

            let remaining = deadline - ContinuousClock.now
            let timeoutTask = Task { @MainActor in
                if remaining > .zero {
                    try? await Task.sleep(for: remaining)
                }
                resumeOnce()
            }

            coordinator.animate(alongsideTransition: nil) { _ in
                Task { @MainActor in
                    timeoutTask.cancel()
                    resumeOnce()
                }
            }
        }
    }
}
