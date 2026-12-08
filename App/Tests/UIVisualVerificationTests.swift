import Foundation
import NovelCore
import Observation
import SwiftUI
import Synchronization
import Testing
import UIKit

@testable import NovelNative

@MainActor
struct UIVisualVerificationTests {
    @Test("点选联想标签时不提前清空候选项导致键盘栏弹跳")
    func applyingTagSuggestionDoesNotClearSuggestionsBeforeRefresh() async throws {
        let pack = InMemoryCooccurrenceDataPackManager(initiallyInstalled: true)
        let settings = TestModelFactory.makeSettingsModel(
            credentials: InMemoryCredentialStore(),
            http: OfflineHTTPClient(),
            cooccurrencePack: pack
        )
        settings.load()
        await settings.catalogPacks.refreshCooccurrenceStatus()

        let model = TestModelFactory.makeGenerateModel(
            settings: settings,
            tagCatalog: InMemoryTagCatalogRepository.previewSample(),
            cooccurrencePack: pack
        )

        model.activePromptText = "水手服"
        model.scheduleTagSuggestions(for: model.activePromptText, debounceMilliseconds: 0)
        for _ in 0..<40 {
            if !model.tagSuggestions.isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        let first = try #require(model.tagSuggestions.first)
        model.applyTagSuggestion(first)

        // 同步阶段保留上一帧联想项，避免 30ms 内联想条闪退闪现造成 48pt 弹跳
        #expect(!model.tagSuggestions.isEmpty)

        for _ in 0..<40 {
            if model.tagSuggestions.contains(where: { $0.source == .cooccurrencePrediction }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.tagSuggestions.contains(where: { $0.source == .cooccurrencePrediction }))
    }

    @Test("各根级 Tab 与主页面编辑态均可在模拟器窗口完成布局而不崩溃")
    func rootViewsLayoutCleanlyAcrossTabsAndEditingState() async throws {
        guard
            let windowScene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first,
            let window = windowScene.windows.first(where: \.isKeyWindow) ?? windowScene.windows.first
        else {
            return
        }

        let originalRoot = window.rootViewController
        defer { window.rootViewController = originalRoot }

        let deps = AppDependencies.preview(
            credentials: InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-preview"])
        )
        let app = AppModel(dependencies: deps)
        app.isOnboardingPresented = false

        let host = UIHostingController(rootView: RootView(app: app))
        window.rootViewController = host
        window.makeKeyAndVisible()

        for tab in [AppTab.generate, .gallery, .recipe, .settings, .generate] {
            app.selectedTab = tab
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(30))
        }

        app.generate.isPromptEditing = true
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(30))

        #expect(host.view.bounds.width > 0)
        #expect(host.view.bounds.height > 0)
    }

    @Test("大图会话态修改 zoomTargetRecordID 不触发 Observable 刷新，修改 currentRecordID 正常触发")
    func viewerSessionStateIsolatesZoomTargetFromObservation() {
        let firstID = UUID()
        let secondID = UUID()
        let thirdID = UUID()
        let state = GalleryViewerSessionState(currentRecordID: firstID)

        let didInvalidate = Mutex(false)
        withObservationTracking {
            _ = state.currentRecordID
            _ = state.isZoomed
        } onChange: {
            didInvalidate.withLock { $0 = true }
        }

        // 模拟 scrollViewWillEndDragging 仅更新 zoomTargetRecordID，不触发 SwiftUI 重算
        state.zoomTargetRecordID = secondID
        #expect(state.zoomTargetRecordID == secondID)
        #expect(!didInvalidate.withLock { $0 })

        // 模拟页面停稳 commitSettledPage 更新 currentRecordID，正常通知底栏刷新
        state.currentRecordID = thirdID
        #expect(state.currentRecordID == thirdID)
        #expect(didInvalidate.withLock { $0 })
    }

    @Test("图库原生导航容器推入大图浏览页并连续快速返回重进不崩溃且状态收敛")
    func galleryNavigationPushPopViewerStateConverges() async throws {
        guard
            let windowScene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first,
            let window = windowScene.windows.first(where: \.isKeyWindow) ?? windowScene.windows.first
        else {
            return
        }

        let originalRoot = window.rootViewController
        defer { window.rootViewController = originalRoot }

        let deps = AppDependencies.preview(
            credentials: InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-preview"])
        )
        let app = AppModel(dependencies: deps)
        app.isOnboardingPresented = false
        app.selectedTab = .gallery

        let pngData = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16)).pngData { ctx in
            UIColor.systemIndigo.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }
        let params = ImageGenerationParams(model: .v45Full, prompt: "test artwork")
        await app.gallery.ingestGeneratedImagesAsync(
            [GeneratedImage(data: pngData, format: .png), GeneratedImage(data: pngData, format: .png)],
            params: params
        )
        #expect(app.gallery.filteredItems.count == 2)

        let host = UIHostingController(rootView: RootView(app: app))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(120))

        #expect(!app.gallery.isViewerPresented)

        func findCollectionView(in view: UIView) -> UICollectionView? {
            if let cv = view as? UICollectionView { return cv }
            for sub in view.subviews {
                if let found = findCollectionView(in: sub) { return found }
            }
            return nil
        }

        if let cv = findCollectionView(in: host.view), let delegate = cv.delegate {
            let firstPath = IndexPath(item: 0, section: 0)
            let secondPath = IndexPath(item: 1, section: 0)
            delegate.collectionView?(cv, didSelectItemAt: firstPath)
            try await Task.sleep(for: .milliseconds(40))
            #expect(app.gallery.isViewerPresented)

            // 模拟进入动画途中立即返回并在收敛期间（30ms 后，远短于 500ms 弹簧尾部）立刻点开下一张
            if let nav = findNavigationController(from: host) {
                nav.popViewController(animated: true)
                try await Task.sleep(for: .milliseconds(30))
                delegate.collectionView?(cv, didSelectItemAt: secondPath)
                try await Task.sleep(for: .milliseconds(80))
                #expect(nav.viewControllers.count == 2)
                #expect(app.gallery.isViewerPresented)

                nav.popViewController(animated: false)
                try await Task.sleep(for: .milliseconds(80))
                #expect(nav.viewControllers.count == 1)
                #expect(!app.gallery.isViewerPresented)
            }
        }
        #expect(host.view.bounds.width > 0)
    }

    private func findNavigationController(from root: UIViewController) -> UINavigationController? {
        if let nav = root as? UINavigationController, nav.viewControllers.count >= 2 {
            return nav
        }
        for child in root.children {
            if let found = findNavigationController(from: child) {
                return found
            }
        }
        return nil
    }
}
