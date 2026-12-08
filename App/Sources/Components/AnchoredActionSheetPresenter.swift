import SwiftUI
import UIKit

/// 基于系统原生 `UIAlertController(.actionSheet)` 与 `UIPopoverPresentationController` 的精确锚定破坏性确认弹窗。
///
/// 解决 iOS 26 中两类高频错位缺陷：
/// 1. 屏幕底缘 `GlassEffectContainer` 内的 SwiftUI `Menu` 会原地展开并压住整排底部操作栏；
/// 2. 挂在液态玻璃按钮上的 SwiftUI `.confirmationDialog` 易丢失 `sourceView` 坐标而漂移至屏幕顶部。
///
/// 通过将零交互锚点视图直接置于触发按钮背景层，显式绑定 `sourceView`、`sourceRect` 与 `permittedArrowDirections = .down`，
/// 确保在 iPhone 与 iPad 上均以系统原生液态玻璃 Action Sheet 精准浮起于按钮正上方，绝不遮挡底栏。
extension View {
    func anchoredDestructiveActionSheet(
        isPresented: Binding<Bool>,
        title: String,
        confirmTitle: String,
        overrideInterfaceStyle: UIUserInterfaceStyle = .unspecified,
        onConfirm: @escaping () -> Void
    ) -> some View {
        background {
            AnchoredActionSheetAnchorView(
                isPresented: isPresented,
                title: title,
                confirmTitle: confirmTitle,
                overrideInterfaceStyle: overrideInterfaceStyle,
                onConfirm: onConfirm
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

private struct AnchoredActionSheetAnchorView: UIViewRepresentable {
    @Binding var isPresented: Bool
    let title: String
    let confirmTitle: String
    let overrideInterfaceStyle: UIUserInterfaceStyle
    let onConfirm: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(isPresented: $isPresented)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        let coordinator = context.coordinator
        coordinator.isPresented = $isPresented
        coordinator.onConfirm = onConfirm
        coordinator.anchorView = uiView
        coordinator.title = title
        coordinator.confirmTitle = confirmTitle
        coordinator.overrideInterfaceStyle = overrideInterfaceStyle

        if isPresented {
            coordinator.presentIfNeeded(from: uiView)
        } else {
            coordinator.dismissIfNeeded()
        }
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.tearDown()
    }

    fileprivate static func hostViewController(from view: UIView) -> UIViewController? {
        var responder: UIResponder? = view.next
        var hostController: UIViewController?
        while let current = responder {
            if let vc = current as? UIViewController {
                hostController = vc
                break
            }
            responder = current.next
        }
        guard var top = hostController ?? view.window?.rootViewController else {
            return nil
        }
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }

    @MainActor
    final class Coordinator: NSObject, UIPopoverPresentationControllerDelegate {
        var isPresented: Binding<Bool>
        var onConfirm: (() -> Void)?
        weak var anchorView: UIView?
        var title = ""
        var confirmTitle = ""
        var overrideInterfaceStyle: UIUserInterfaceStyle = .unspecified

        weak var presentedAlert: UIAlertController?
        private var isWaitingForDismissTransition = false
        private var retryTask: Task<Void, Never>?

        init(isPresented: Binding<Bool>) {
            self.isPresented = isPresented
        }

        func presentIfNeeded(from uiView: UIView) {
            guard presentedAlert == nil else { return }
            guard uiView.window != nil, !uiView.bounds.isEmpty,
                let presenter = AnchoredActionSheetAnchorView.hostViewController(from: uiView)
            else {
                resetBindingAsync()
                return
            }

            if let existing = presenter.presentedViewController {
                if existing.isBeingDismissed {
                    guard !isWaitingForDismissTransition else { return }
                    isWaitingForDismissTransition = true
                    if let transitionCoordinator = existing.transitionCoordinator {
                        transitionCoordinator.animate(alongsideTransition: nil) { [weak self] _ in
                            Task { @MainActor [weak self] in
                                guard let self else { return }
                                self.isWaitingForDismissTransition = false
                                guard self.isPresented.wrappedValue, let anchor = self.anchorView else { return }
                                self.presentIfNeeded(from: anchor)
                            }
                        }
                    } else {
                        retryTask?.cancel()
                        retryTask = Task { @MainActor [weak self] in
                            try? await Task.sleep(for: .milliseconds(80))
                            guard !Task.isCancelled, let self else { return }
                            self.isWaitingForDismissTransition = false
                            self.retryTask = nil
                            guard self.isPresented.wrappedValue, let anchor = self.anchorView else { return }
                            self.presentIfNeeded(from: anchor)
                        }
                    }
                    return
                }
                // 已有其他非退场中的弹窗占位，主动复位避免绑定永久卡在 true
                resetBindingAsync()
                return
            }

            let alert = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
            if overrideInterfaceStyle != .unspecified {
                alert.overrideUserInterfaceStyle = overrideInterfaceStyle
            }

            alert.addAction(
                UIAlertAction(title: confirmTitle, style: .destructive) { [weak self] _ in
                    self?.handleDismiss(confirmed: true)
                }
            )
            alert.addAction(
                UIAlertAction(title: String(localized: "取消"), style: .cancel) { [weak self] _ in
                    self?.handleDismiss(confirmed: false)
                }
            )

            if let popover = alert.popoverPresentationController {
                popover.sourceView = uiView
                popover.sourceRect = uiView.bounds
                popover.permittedArrowDirections = .down
                popover.delegate = self
            }

            presentedAlert = alert
            presenter.present(alert, animated: true)
            if alert.presentingViewController == nil {
                presentedAlert = nil
                resetBindingAsync()
            }
        }

        func dismissIfNeeded() {
            retryTask?.cancel()
            retryTask = nil
            isWaitingForDismissTransition = false
            if let alert = presentedAlert {
                presentedAlert = nil
                if alert.presentingViewController != nil {
                    alert.dismiss(animated: true)
                }
            }
        }

        func tearDown() {
            retryTask?.cancel()
            retryTask = nil
            isWaitingForDismissTransition = false
            anchorView = nil
            if let alert = presentedAlert {
                presentedAlert = nil
                if alert.presentingViewController != nil {
                    alert.dismiss(animated: false)
                }
            }
            if isPresented.wrappedValue {
                resetBindingAsync()
            }
        }

        private func resetBindingAsync() {
            Task { @MainActor [weak self] in
                guard let self, self.isPresented.wrappedValue else { return }
                self.isPresented.wrappedValue = false
            }
        }

        func handleDismiss(confirmed: Bool) {
            presentedAlert = nil
            isPresented.wrappedValue = false
            if confirmed {
                onConfirm?()
            }
        }

        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            presentedAlert = nil
            isPresented.wrappedValue = false
        }

        func popoverPresentationController(
            _ popoverPresentationController: UIPopoverPresentationController,
            willRepositionPopoverTo rect: UnsafeMutablePointer<CGRect>,
            in view: AutoreleasingUnsafeMutablePointer<UIView>
        ) {
            guard let anchorView, anchorView.window != nil, !anchorView.bounds.isEmpty else { return }
            view.pointee = anchorView
            rect.pointee = anchorView.bounds
        }
    }
}
