import Foundation
import NovelCore
import Testing
import UIKit

@testable import NovelNative

@MainActor
struct HeaderAndTransitionTests {
    @Test("根级单行内联大标题字体采用 28pt Bold 并支持动态字体缩放")
    func inlineLargeTitleFontScalesWithDynamicType() {
        let standardTraits = UITraitCollection(preferredContentSizeCategory: .large)
        let accessibilityTraits = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraLarge)

        let standardFont = AppNavigationBarStyle.inlineLargeTitleFont(compatibleWith: standardTraits)
        let accessibilityFont = AppNavigationBarStyle.inlineLargeTitleFont(compatibleWith: accessibilityTraits)

        #expect(standardFont.pointSize == AppNavigationBarStyle.inlineLargeTitleBasePointSize)
        #expect(standardFont.fontDescriptor.symbolicTraits.contains(.traitBold))
        #expect(accessibilityFont.pointSize > standardFont.pointSize)
    }

    @Test("applyRootInlineLargeTitle 按宽度切换展示模式且仅配置当前根 navigationItem 而不污染二级子页")
    func applyRootInlineLargeTitleScopesToRootNavigationItemOnly() throws {
        let navigationBar = UINavigationBar()
        let rootItem = UINavigationItem(title: "设置")
        let childItem = UINavigationItem(title: "AI 模型")

        // Compact 宽度保持单行内联大标题（.inline）
        AppNavigationBarStyle.applyRootInlineLargeTitle(
            to: navigationBar,
            navigationItem: rootItem,
            isRegularWidth: false
        )

        #expect(navigationBar.prefersLargeTitles)
        #expect(rootItem.largeTitleDisplayMode == .inline)

        // Regular 宽度（iPad 顶部 TabBar 共存）切换为 .always 防止主/副标题被顶部栏抑制
        AppNavigationBarStyle.applyRootInlineLargeTitle(
            to: navigationBar,
            navigationItem: rootItem,
            isRegularWidth: true
        )

        #expect(navigationBar.prefersLargeTitles)
        #expect(rootItem.largeTitleDisplayMode == .always)

        let appearances = [
            try #require(rootItem.standardAppearance),
            try #require(rootItem.scrollEdgeAppearance),
            try #require(rootItem.compactAppearance),
        ]

        let expectedFont = AppNavigationBarStyle.inlineLargeTitleFont()
        let defaultBaseline = UINavigationBarAppearance()
        defaultBaseline.configureWithDefaultBackground()
        let baselineInlineFont = defaultBaseline.titleTextAttributes[.font] as? UIFont

        for appearance in appearances {
            let font = try #require(appearance.largeTitleTextAttributes[.font] as? UIFont)
            let color = try #require(appearance.largeTitleTextAttributes[.foregroundColor] as? UIColor)
            #expect(font.pointSize == expectedFont.pointSize)
            #expect(font.fontDescriptor.symbolicTraits.contains(.traitBold))
            #expect(color == UIColor.label)
            // 普通 titleTextAttributes 维持系统默认，不被 28pt 大标题字体覆写
            #expect((appearance.titleTextAttributes[.font] as? UIFont) == baselineInlineFont)
        }

        // 二级子页的 navigationItem 保持原生未污染状态
        #expect(childItem.standardAppearance == nil)
        #expect(childItem.scrollEdgeAppearance == nil)
        #expect(childItem.compactAppearance == nil)
        #expect(childItem.largeTitleDisplayMode == .automatic)
    }

    @Test("图库根 navigationItem 应用统一大标题样式后保留原生日期副标题")
    func applyRootInlineLargeTitlePreservesGalleryDateSubtitle() {
        let navigationBar = UINavigationBar()
        let galleryRootItem = UINavigationItem(title: "图库")
        galleryRootItem.subtitle = "今天"
        galleryRootItem.largeSubtitle = "今天"

        AppNavigationBarStyle.applyRootInlineLargeTitle(
            to: navigationBar,
            navigationItem: galleryRootItem
        )

        #expect(galleryRootItem.title == "图库")
        #expect(galleryRootItem.subtitle == "今天")
        #expect(galleryRootItem.largeSubtitle == "今天")
    }

    @Test("根级 Tab 顺序下标与切换方向计算符合左到右布局")
    func tabOrderAndSwitchDirection() {
        #expect(AppTab.generate.orderIndex == 0)
        #expect(AppTab.gallery.orderIndex == 1)
        #expect(AppTab.recipe.orderIndex == 2)
        #expect(AppTab.settings.orderIndex == 3)

        #expect(tabSwitchDirection(from: .generate, to: .gallery) == 1)
        #expect(tabSwitchDirection(from: .generate, to: .settings) == 1)
        #expect(tabSwitchDirection(from: .gallery, to: .recipe) == 1)
        #expect(tabSwitchDirection(from: .recipe, to: .settings) == 1)

        #expect(tabSwitchDirection(from: .settings, to: .generate) == -1)
        #expect(tabSwitchDirection(from: .recipe, to: .gallery) == -1)
        #expect(tabSwitchDirection(from: .gallery, to: .generate) == -1)

        #expect(tabSwitchDirection(from: .generate, to: .generate) == 0)
        #expect(tabSwitchDirection(from: .settings, to: .settings) == 0)
    }

    @Test("Tab 切换过渡参数在普通模式与 Reduce Motion 下分别输出方向微移与纯淡入淡出")
    func tabSwitchTransitionSpecMetrics() {
        #expect(TabSwitchTransitionSpec.duration(reduceMotion: false) == 0.24)
        #expect(TabSwitchTransitionSpec.duration(reduceMotion: true) == 0.15)

        #expect(TabSwitchTransitionSpec.outgoingOffsetX(direction: 1, reduceMotion: false) == -10)
        #expect(TabSwitchTransitionSpec.incomingStartOffsetX(direction: 1, reduceMotion: false) == 16)
        #expect(TabSwitchTransitionSpec.outgoingOffsetX(direction: -1, reduceMotion: false) == 10)
        #expect(TabSwitchTransitionSpec.incomingStartOffsetX(direction: -1, reduceMotion: false) == -16)

        #expect(TabSwitchTransitionSpec.outgoingOffsetX(direction: 1, reduceMotion: true) == 0)
        #expect(TabSwitchTransitionSpec.incomingStartOffsetX(direction: 1, reduceMotion: true) == 0)
        #expect(TabSwitchTransitionSpec.outgoingOffsetX(direction: -1, reduceMotion: true) == 0)
        #expect(TabSwitchTransitionSpec.incomingStartOffsetX(direction: -1, reduceMotion: true) == 0)
    }

    @Test("TabBarControllerDelegateProxy 透明转发未拦截回调并仅在允许切换异页时触发快照钩子")
    func tabBarDelegateProxyForwardsAndCapturesOnSwitchOnly() {
        let controller = UITabBarController()
        let firstVC = UIViewController()
        let secondVC = UIViewController()
        controller.viewControllers = [firstVC, secondVC]
        controller.selectedViewController = firstVC

        let originalDelegate = SpyTabBarControllerDelegate()
        let proxy = TabBarControllerDelegateProxy()
        proxy.originalDelegate = originalDelegate

        var capturedCount = 0
        proxy.onWillSelectTab = { _ in
            capturedCount += 1
        }

        // 未拦截的 didSelect selector 必须完整转发给原代理
        let didSelectSelector = #selector(UITabBarControllerDelegate.tabBarController(_:didSelect:))
        #expect(proxy.responds(to: didSelectSelector))
        #expect((proxy.forwardingTarget(for: didSelectSelector) as AnyObject?) === originalDelegate)

        // 点击当前已选中 Tab 不触发快照捕获
        let reselectAllowed = proxy.tabBarController(controller, shouldSelect: firstVC)
        #expect(reselectAllowed)
        #expect(capturedCount == 0)

        // 原代理拒绝切换时不触发快照捕获
        originalDelegate.allowsSelection = false
        let deniedAllowed = proxy.tabBarController(controller, shouldSelect: secondVC)
        #expect(!deniedAllowed)
        #expect(capturedCount == 0)

        // 允许切往其他 Tab 时触发快照捕获
        originalDelegate.allowsSelection = true
        let switchAllowed = proxy.tabBarController(controller, shouldSelect: secondVC)
        #expect(switchAllowed)
        #expect(capturedCount == 1)
    }

    @Test("AppModel.selectTab 在修改 selectedTab 前同步通知预快照钩子且同页不重复触发")
    func appModelSelectTabNotifiesBeforeMutation() {
        let app = AppModel(
            dependencies: .preview(
                credentials: InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-test"])
            )
        )
        #expect(app.selectedTab == .generate)

        var recordedTransitions: [(AppTab, AppTab, AppTab)] = []
        app.onWillChangeTab = { previous, next in
            recordedTransitions.append((previous, next, app.selectedTab))
        }

        app.selectTab(.generate)
        #expect(recordedTransitions.isEmpty)

        app.selectTab(.settings)
        #expect(app.selectedTab == .settings)
        #expect(recordedTransitions.count == 1)
        #expect(recordedTransitions[0].0 == .generate)
        #expect(recordedTransitions[0].1 == .settings)
        // 回调触发时 selectedTab 仍保持旧页，确保能在切页前截获离场视图快照
        #expect(recordedTransitions[0].2 == .generate)
    }

    @Test("仅图库 Tab 允许下滑滚动收缩底部导航栏，生成、配方与设置保持常驻不收缩")
    func tabBarMinimizeBehaviorScopesStrictlyToGallery() {
        #expect(RootView.minimizesTabBarOnScrollDown(for: .gallery))
        #expect(!RootView.minimizesTabBarOnScrollDown(for: .generate))
        #expect(!RootView.minimizesTabBarOnScrollDown(for: .recipe))
        #expect(!RootView.minimizesTabBarOnScrollDown(for: .settings))
    }
}

private final class SpyTabBarControllerDelegate: NSObject, UITabBarControllerDelegate {
    var allowsSelection = true
    var didSelectCount = 0

    func tabBarController(
        _ tabBarController: UITabBarController,
        shouldSelect viewController: UIViewController
    ) -> Bool {
        allowsSelection
    }

    func tabBarController(
        _ tabBarController: UITabBarController,
        didSelect viewController: UIViewController
    ) {
        didSelectCount += 1
    }
}
