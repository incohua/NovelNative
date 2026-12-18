import SwiftUI
import UIKit

/// 统一根级页面（图库 / 配方 / 设置）单行内联大标题的字体与导航栏外观配置。
///
/// 仅作用于当前根页面的 `navigationItem`，绝不修改 `UINavigationBar.appearance()` 全局代理，
/// 以免影响二级 push 子页（如「AI 模型」「关于」「大图预览」）的原生居中 `.inline` 标题。
enum AppNavigationBarStyle {
    /// 根级单行内联大标题基准字号（28pt Bold），经 `UIFontMetrics(.title1)` 支持动态字体缩放。
    static let inlineLargeTitleBasePointSize: CGFloat = 28

    /// 返回支持动态字体缩放的根级单行内联大标题字体。
    static func inlineLargeTitleFont(
        compatibleWith traitCollection: UITraitCollection? = nil
    ) -> UIFont {
        let baseFont = UIFont.systemFont(ofSize: inlineLargeTitleBasePointSize, weight: .bold)
        return UIFontMetrics(forTextStyle: .title1).scaledFont(
            for: baseFont,
            compatibleWith: traitCollection
        )
    }

    /// 构造根级单行内联大标题外观：仅显式覆写 `largeTitleTextAttributes`，保持普通 `titleTextAttributes` 原生不变。
    static func makeRootInlineLargeAppearance(
        transparentBackground: Bool,
        compatibleWith traitCollection: UITraitCollection? = nil
    ) -> UINavigationBarAppearance {
        let appearance = UINavigationBarAppearance()
        if transparentBackground {
            appearance.configureWithTransparentBackground()
        } else {
            appearance.configureWithDefaultBackground()
        }
        appearance.largeTitleTextAttributes = [
            .font: inlineLargeTitleFont(compatibleWith: traitCollection),
            .foregroundColor: UIColor.label,
        ]
        return appearance
    }

    /// 对根页面的 `navigationBar` 与 `navigationItem` 应用统一大标题字号与基线：
    /// Compact 保持单行内联大标题（`.inline`），Regular 顶部 TabBar 共存时自动使用 `.always` 防止标题与副标题被顶部 TabBar 抑制吞掉。
    static func applyRootInlineLargeTitle(
        to navigationBar: UINavigationBar,
        navigationItem: UINavigationItem,
        isRegularWidth: Bool? = nil
    ) {
        let regular = isRegularWidth ?? (navigationBar.traitCollection.horizontalSizeClass == .regular)
        navigationBar.prefersLargeTitles = true
        navigationItem.largeTitleDisplayMode = regular ? .always : .inline

        let standard = makeRootInlineLargeAppearance(transparentBackground: false)
        let scrollEdge = makeRootInlineLargeAppearance(transparentBackground: true)
        let compact = makeRootInlineLargeAppearance(transparentBackground: false)

        navigationItem.standardAppearance = standard
        navigationItem.scrollEdgeAppearance = scrollEdge
        navigationItem.compactAppearance = compact
    }
}

extension View {
    /// 为 SwiftUI `NavigationStack` 根页面应用与图库一致的单行内联大标题字号与外观。
    func appRootInlineLargeHeader() -> some View {
        background {
            RootInlineLargeHeaderInstaller()
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    /// 挂载根页顶部筛选条：
    /// Compact（`.inlineLarge`）走 `.safeAreaBar(edge: .top)` 融合滚动柔边；
    /// Regular（`.large` 大标题）改走 `.safeAreaInset(edge: .top)` 规避 iPadOS 26 `FB21613303`
    /// （`safeAreaBar` 与 `.large` 大标题并存时静止态把主/副标题柔化冲淡的系统缺陷）。
    @ViewBuilder
    func appTopFilterBar<BarContent: View>(
        isRegularLayout: Bool,
        @ViewBuilder content: @escaping () -> BarContent
    ) -> some View {
        if isRegularLayout {
            scrollEdgeEffectStyle(.soft, for: .bottom)
                .safeAreaInset(edge: .top, spacing: 0, content: content)
        } else {
            scrollEdgeEffectStyle(.soft, for: .all)
                .safeAreaBar(edge: .top, content: content)
        }
    }
}

/// 零尺寸不可交互桥接器：在所属根 `UIHostingController` 挂载到导航栈后，仅配置根 `navigationItem` 外观。
private struct RootInlineLargeHeaderInstaller: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> RootInlineLargeHeaderController {
        RootInlineLargeHeaderController()
    }

    func updateUIViewController(_ uiViewController: RootInlineLargeHeaderController, context: Context) {
        uiViewController.applyIfAttachedToRoot()
    }
}

private final class RootInlineLargeHeaderController: UIViewController {
    private weak var lastAppliedNavigationItem: UINavigationItem?
    private var lastAppliedIsRegularWidth: Bool?
    private var lastAppliedContentSizeCategory: UIContentSizeCategory?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.isHidden = true
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        registerForTraitChanges([UITraitHorizontalSizeClass.self, UITraitPreferredContentSizeCategory.self]) {
            (self: Self, _: UITraitCollection) in
            self.applyIfAttachedToRoot(force: true)
        }
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        applyIfAttachedToRoot(force: false)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        applyIfAttachedToRoot(force: false)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        applyIfAttachedToRoot(force: false)
    }

    func applyIfAttachedToRoot(force: Bool = false) {
        guard let navigationController else { return }
        guard let hostController = resolveDirectNavigationChild(in: navigationController),
            navigationController.viewControllers.first === hostController
        else {
            return
        }
        let navigationItem = hostController.navigationItem
        let isRegularWidth = navigationController.navigationBar.traitCollection.horizontalSizeClass == .regular
        let contentSizeCategory = traitCollection.preferredContentSizeCategory

        if !force,
            lastAppliedNavigationItem === navigationItem,
            lastAppliedIsRegularWidth == isRegularWidth,
            lastAppliedContentSizeCategory == contentSizeCategory
        {
            return
        }

        lastAppliedNavigationItem = navigationItem
        lastAppliedIsRegularWidth = isRegularWidth
        lastAppliedContentSizeCategory = contentSizeCategory

        AppNavigationBarStyle.applyRootInlineLargeTitle(
            to: navigationController.navigationBar,
            navigationItem: navigationItem,
            isRegularWidth: isRegularWidth
        )
    }

    private func resolveDirectNavigationChild(in navigationController: UINavigationController) -> UIViewController? {
        var current: UIViewController? = self
        while let candidate = current {
            if candidate.parent === navigationController {
                return candidate
            }
            current = candidate.parent
        }
        return nil
    }
}
