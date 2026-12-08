import SwiftUI
import UIKit

/// 标记由 `GalleryNavigationController` 推入的大图浏览控制器，供导航代理识别而不暴露泛型参数。
@MainActor
protocol GalleryViewerPresentingController: UIViewController {
    var activeRecordID: UUID? { get }
}

/// 图库专属原生 `UINavigationController` 容器：
/// 替代 SwiftUI `NavigationStack` + 模态 `present` 组合，使大图预览直接以 `pushViewController` +
/// `UIViewController.Transition.zoom` 进出，原生支持进入动画中途打断与滑出收敛期间零延迟重入，
/// 同时承载图库顶栏按钮与 `UISearchController` 搜索抽屉。
struct GalleryNavigationContainerView<RootContent: View>: UIViewControllerRepresentable {
    let isRecordsEmpty: Bool
    let isSelecting: Bool
    let areAllSelected: Bool
    /// 左上内联大标题：普通态为「图库」，选择态为「选择项目」或「已选 N 项」；不进导航栏快照，避免勾选计数变化重建按钮。
    let title: String
    /// 大标题下方的原生副标题：普通浏览态实时展示可见日期范围，多选态为 `nil`；不进导航栏快照。
    let subtitle: String?
    let sortOrder: GallerySortOrder
    let gridStyle: GalleryGridStyle
    let searchText: String
    let onSearchTextChanged: (String) -> Void
    let onSelectSortOrder: (GallerySortOrder) -> Void
    let onSelectGridStyle: (GalleryGridStyle) -> Void
    let onOpenTagManager: () -> Void
    let onEnterSelectionMode: () -> Void
    let onExitSelectionMode: () -> Void
    let onToggleSelectAll: () -> Void
    let onViewerPresentationChanged: (Bool) -> Void
    @ViewBuilder let rootContent: () -> RootContent

    func makeUIViewController(context: Context) -> UINavigationController {
        let controller = GalleryNavigationController(rootContent: rootContent())
        controller.applyUpdate(makeState(), rootContent: rootContent())
        return controller
    }

    func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {
        guard let controller = uiViewController as? GalleryNavigationController<RootContent> else {
            return
        }
        controller.applyUpdate(makeState(), rootContent: rootContent())
    }

    private func makeState() -> GalleryNavigationBarState {
        GalleryNavigationBarState(
            isRecordsEmpty: isRecordsEmpty,
            isSelecting: isSelecting,
            areAllSelected: areAllSelected,
            title: title,
            subtitle: subtitle,
            sortOrder: sortOrder,
            gridStyle: gridStyle,
            searchText: searchText,
            onSearchTextChanged: onSearchTextChanged,
            onSelectSortOrder: onSelectSortOrder,
            onSelectGridStyle: onSelectGridStyle,
            onOpenTagManager: onOpenTagManager,
            onEnterSelectionMode: onEnterSelectionMode,
            onExitSelectionMode: onExitSelectionMode,
            onToggleSelectAll: onToggleSelectAll,
            onViewerPresentationChanged: onViewerPresentationChanged
        )
    }
}

private struct GalleryNavigationBarSnapshot: Equatable {
    let isRecordsEmpty: Bool
    let isSelecting: Bool
    let areAllSelected: Bool
    let isSearchBarPresented: Bool
    let isRegularWidth: Bool
}

private struct GalleryNavigationBarState {
    let isRecordsEmpty: Bool
    let isSelecting: Bool
    let areAllSelected: Bool
    let title: String
    let subtitle: String?
    let sortOrder: GallerySortOrder
    let gridStyle: GalleryGridStyle
    let searchText: String
    let onSearchTextChanged: (String) -> Void
    let onSelectSortOrder: (GallerySortOrder) -> Void
    let onSelectGridStyle: (GalleryGridStyle) -> Void
    let onOpenTagManager: () -> Void
    let onEnterSelectionMode: () -> Void
    let onExitSelectionMode: () -> Void
    let onToggleSelectAll: () -> Void
    let onViewerPresentationChanged: (Bool) -> Void

    func snapshot(isSearchBarPresented: Bool, isRegularWidth: Bool) -> GalleryNavigationBarSnapshot {
        GalleryNavigationBarSnapshot(
            isRecordsEmpty: isRecordsEmpty,
            isSelecting: isSelecting,
            areAllSelected: areAllSelected,
            isSearchBarPresented: isSearchBarPresented,
            isRegularWidth: isRegularWidth
        )
    }
}

private final class GalleryRootHostingController<Content: View>: UIHostingController<Content> {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        definesPresentationContext = true
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
        if let navigationBar = navigationController?.navigationBar {
            AppNavigationBarStyle.applyRootInlineLargeTitle(
                to: navigationBar,
                navigationItem: navigationItem,
                isRegularWidth: traitCollection.horizontalSizeClass == .regular
            )
        }
    }
}

private final class GalleryNavigationController<RootContent: View>: UINavigationController,
    UINavigationControllerDelegate,
    UISearchControllerDelegate,
    UISearchResultsUpdating
{
    private let rootHostingController: GalleryRootHostingController<RootContent>
    private lazy var searchController: UISearchController = {
        let controller = UISearchController(searchResultsController: nil)
        controller.obscuresBackgroundDuringPresentation = false
        controller.delegate = self
        controller.searchResultsUpdater = self
        controller.searchBar.placeholder = String(localized: "提示词、中文或 #标签")
        return controller
    }()

    private var lastSnapshot: GalleryNavigationBarSnapshot?
    private var hasAppliedInitialNavigationBar = false
    private var isSearchBarPresented = false
    private var isSyncingSearchText = false
    private var lastReportedViewerPresented = false

    private var sortOrder: GallerySortOrder = .newestFirst
    private var gridStyle: GalleryGridStyle = .square

    private var onSearchTextChanged: (String) -> Void = { _ in }
    private var onSelectSortOrder: (GallerySortOrder) -> Void = { _ in }
    private var onSelectGridStyle: (GalleryGridStyle) -> Void = { _ in }
    private var onOpenTagManager: () -> Void = {}
    private var onEnterSelectionMode: () -> Void = {}
    private var onExitSelectionMode: () -> Void = {}
    private var onToggleSelectAll: () -> Void = {}
    private var onViewerPresentationChanged: (Bool) -> Void = { _ in }

    init(rootContent: RootContent) {
        self.rootHostingController = GalleryRootHostingController(rootView: rootContent)
        super.init(rootViewController: rootHostingController)
        delegate = self
        AppNavigationBarStyle.applyRootInlineLargeTitle(
            to: navigationBar,
            navigationItem: rootHostingController.navigationItem
        )
        registerForTraitChanges([UITraitHorizontalSizeClass.self]) {
            (self: Self, _: UITraitCollection) in
            self.handleHorizontalSizeClassChanged()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        handleHorizontalSizeClassChanged()
    }

    private var isRegularHorizontalWidth: Bool {
        traitCollection.horizontalSizeClass == .regular
    }

    private func handleHorizontalSizeClassChanged() {
        let isRegular = isRegularHorizontalWidth
        AppNavigationBarStyle.applyRootInlineLargeTitle(
            to: navigationBar,
            navigationItem: rootHostingController.navigationItem,
            isRegularWidth: isRegular
        )
        guard let current = lastSnapshot else { return }
        guard current.isRegularWidth != isRegular else { return }
        let next = GalleryNavigationBarSnapshot(
            isRecordsEmpty: current.isRecordsEmpty,
            isSelecting: current.isSelecting,
            areAllSelected: current.areAllSelected,
            isSearchBarPresented: isRegular ? false : isSearchBarPresented,
            isRegularWidth: isRegular
        )
        lastSnapshot = next
        applyNavigationBar(for: next, animated: false)
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
        nil
    }

    func applyUpdate(_ state: GalleryNavigationBarState, rootContent: RootContent) {
        sortOrder = state.sortOrder
        gridStyle = state.gridStyle
        onSearchTextChanged = state.onSearchTextChanged
        onSelectSortOrder = state.onSelectSortOrder
        onSelectGridStyle = state.onSelectGridStyle
        onOpenTagManager = state.onOpenTagManager
        onEnterSelectionMode = state.onEnterSelectionMode
        onExitSelectionMode = state.onExitSelectionMode
        onToggleSelectAll = state.onToggleSelectAll
        onViewerPresentationChanged = state.onViewerPresentationChanged

        rootHostingController.rootView = rootContent

        let isRegular = isRegularHorizontalWidth
        if state.isSelecting || state.isRecordsEmpty {
            isSearchBarPresented = false
        } else if !isRegular && !state.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            isSearchBarPresented = true
        }

        let newSnapshot = state.snapshot(
            isSearchBarPresented: isRegular ? false : isSearchBarPresented,
            isRegularWidth: isRegular
        )
        if lastSnapshot != newSnapshot {
            let shouldAnimate = hasAppliedInitialNavigationBar && !UIAccessibility.isReduceMotionEnabled
            lastSnapshot = newSnapshot
            applyNavigationBar(for: newSnapshot, animated: shouldAnimate)
            hasAppliedInitialNavigationBar = true
        }

        // 主标题与日期副标题独立于快照：勾选计数与滚动日期频繁变化时只更新文本，不重建任何按钮。
        let navItem = rootHostingController.navigationItem
        if navItem.title != state.title {
            navItem.title = state.title
        }
        if navItem.subtitle != state.subtitle || navItem.largeSubtitle != state.subtitle {
            let hadSubtitle = navItem.subtitle != nil
            navItem.subtitle = state.subtitle
            navItem.largeSubtitle = state.subtitle
            if hadSubtitle != (state.subtitle != nil) {
                navigationBar.invalidateIntrinsicContentSize()
                navigationBar.setNeedsLayout()
                view.setNeedsLayout()
                view.layoutIfNeeded()
            }
        }

        if !isSyncingSearchText && (searchController.searchBar.text ?? "") != state.searchText {
            isSyncingSearchText = true
            searchController.searchBar.text = state.searchText
            isSyncingSearchText = false
        }
    }

    // MARK: - UISearchResultsUpdating & UISearchControllerDelegate

    func updateSearchResults(for searchController: UISearchController) {
        guard !isSyncingSearchText else { return }
        let currentText = searchController.searchBar.text ?? ""
        onSearchTextChanged(currentText)
    }

    func didDismissSearchController(_ searchController: UISearchController) {
        guard !isRegularHorizontalWidth else { return }
        let currentText = (searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard currentText.isEmpty, isSearchBarPresented else { return }
        isSearchBarPresented = false
        guard let current = lastSnapshot else { return }
        let next = GalleryNavigationBarSnapshot(
            isRecordsEmpty: current.isRecordsEmpty,
            isSelecting: current.isSelecting,
            areAllSelected: current.areAllSelected,
            isSearchBarPresented: false,
            isRegularWidth: current.isRegularWidth
        )
        lastSnapshot = next
        applyNavigationBar(for: next, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    // MARK: - UINavigationControllerDelegate

    func navigationController(
        _ navigationController: UINavigationController,
        willShow viewController: UIViewController,
        animated: Bool
    ) {
        if viewController is any GalleryViewerPresentingController {
            reportViewerPresentation(true)
            return
        }

        guard viewController === rootHostingController else { return }
        if let coordinator = navigationController.transitionCoordinator, coordinator.isInteractive {
            coordinator.notifyWhenInteractionChanges { [weak self, weak navigationController] context in
                guard let self, let navigationController, !context.isCancelled else { return }
                self.reportViewerPresentation(
                    navigationController.topViewController is any GalleryViewerPresentingController
                )
            }
        } else if navigationController.topViewController === rootHostingController {
            reportViewerPresentation(false)
        }
    }

    func navigationController(
        _ navigationController: UINavigationController,
        didShow viewController: UIViewController,
        animated: Bool
    ) {
        reportViewerPresentation(
            navigationController.topViewController is any GalleryViewerPresentingController
        )
    }

    // MARK: - Private Helpers

    private func reportViewerPresentation(_ isPresented: Bool) {
        guard lastReportedViewerPresented != isPresented else { return }
        lastReportedViewerPresented = isPresented
        onViewerPresentationChanged(isPresented)
    }

    private func activateSearch() {
        guard !isSearchBarPresented else {
            searchController.isActive = true
            searchController.searchBar.becomeFirstResponder()
            return
        }
        isSearchBarPresented = true
        if let current = lastSnapshot {
            let next = GalleryNavigationBarSnapshot(
                isRecordsEmpty: current.isRecordsEmpty,
                isSelecting: current.isSelecting,
                areAllSelected: current.areAllSelected,
                isSearchBarPresented: true,
                isRegularWidth: current.isRegularWidth
            )
            lastSnapshot = next
            applyNavigationBar(for: next, animated: !UIAccessibility.isReduceMotionEnabled)
        }
        searchController.isActive = true
        Task { @MainActor [weak self] in
            self?.searchController.searchBar.becomeFirstResponder()
        }
    }

    private func applyNavigationBar(for snapshot: GalleryNavigationBarSnapshot, animated: Bool) {
        let navItem = rootHostingController.navigationItem
        navItem.leftBarButtonItems = []

        let shouldAttachSearch =
            !snapshot.isRecordsEmpty
            && !snapshot.isSelecting
            && (snapshot.isRegularWidth || snapshot.isSearchBarPresented)
        if shouldAttachSearch {
            if navItem.searchController !== searchController {
                navItem.searchController = searchController
            }
            navItem.preferredSearchBarPlacement = Self.searchBarPlacement
            navItem.searchBarPlacementAllowsToolbarIntegration = snapshot.isRegularWidth
            navItem.hidesSearchBarWhenScrolling = false
        } else {
            if searchController.isActive {
                searchController.isActive = false
            }
            if navItem.searchController != nil {
                navItem.searchController = nil
            }
        }

        if snapshot.isSelecting {
            let selectAllItem = UIBarButtonItem(
                title: snapshot.areAllSelected ? String(localized: "取消全选") : String(localized: "全选"),
                primaryAction: UIAction { [weak self] _ in
                    self?.onToggleSelectAll()
                }
            )
            selectAllItem.accessibilityIdentifier = AccessibilityID.Gallery.selectAllButton

            let doneItem = UIBarButtonItem(
                title: String(localized: "完成"),
                primaryAction: UIAction { [weak self] _ in
                    self?.onExitSelectionMode()
                }
            )
            doneItem.style = .prominent
            doneItem.accessibilityIdentifier = AccessibilityID.Gallery.doneButton

            // 右到左排列；`fixedSpace(0)` 让系统把两者拆成各自独立的玻璃组。
            navItem.setRightBarButtonItems([doneItem, .fixedSpace(0), selectAllItem], animated: animated)
            return
        }

        guard !snapshot.isRecordsEmpty, snapshot.isRegularWidth || !snapshot.isSearchBarPresented else {
            navItem.setRightBarButtonItems([], animated: animated)
            return
        }

        let selectItem = UIBarButtonItem(
            title: String(localized: "选择"),
            primaryAction: UIAction { [weak self] _ in
                self?.onEnterSelectionMode()
            }
        )
        selectItem.accessibilityIdentifier = AccessibilityID.Gallery.selectButton

        let moreItem = UIBarButtonItem(
            title: String(localized: "更多"),
            image: UIImage(systemName: AppSymbols.more),
            menu: UIMenu(children: [
                UIDeferredMenuElement.uncached { [weak self] completion in
                    completion(self?.makeDisplayMenuElements() ?? [])
                }
            ])
        )
        moreItem.accessibilityIdentifier = AccessibilityID.Gallery.moreMenu

        if snapshot.isRegularWidth {
            // Regular 宽搜索栏原生集成在顶栏中，不再重复放独立的 🔍 按钮。
            navItem.setRightBarButtonItems([moreItem, .fixedSpace(0), selectItem], animated: animated)
        } else {
            let searchItem = UIBarButtonItem(
                title: String(localized: "搜索"),
                image: UIImage(systemName: AppSymbols.search),
                primaryAction: UIAction { [weak self] _ in
                    self?.activateSearch()
                }
            )
            searchItem.accessibilityIdentifier = AccessibilityID.Gallery.searchButton

            // 右到左：more 与 search 相邻自动合并为同一玻璃胶囊 `[🔍 ⋯]`，左侧 `select` 为独立胶囊。
            navItem.setRightBarButtonItems([moreItem, searchItem, .fixedSpace(0), selectItem], animated: animated)
        }
    }

    /// 打开菜单时才按最新排序方向与网格样式构建，勾选状态不必进导航栏快照。
    private func makeDisplayMenuElements() -> [UIMenuElement] {
        let sortActions = GallerySortOrder.allCases.map { order in
            UIAction(
                title: order.title,
                image: UIImage(systemName: order.symbolName),
                state: sortOrder == order ? .on : .off
            ) { [weak self] _ in
                self?.onSelectSortOrder(order)
            }
        }
        let styleActions = GalleryGridStyle.allCases.map { style in
            UIAction(
                title: style.title,
                image: UIImage(systemName: style.symbolName),
                state: gridStyle == style ? .on : .off
            ) { [weak self] _ in
                self?.onSelectGridStyle(style)
            }
        }
        let tagAction = UIAction(
            title: String(localized: "管理标签"),
            image: UIImage(systemName: AppSymbols.tag)
        ) { [weak self] _ in
            self?.onOpenTagManager()
        }
        return [
            UIMenu(title: "", options: .displayInline, children: sortActions),
            UIMenu(title: "", options: .displayInline, children: styleActions),
            UIMenu(title: "", options: .displayInline, children: [tagAction]),
        ]
    }

    private static var searchBarPlacement: UINavigationItem.SearchBarPlacement { .integrated }
}

#if DEBUG
    private struct GalleryNavigationContainerPreviewHost: View {
        @State private var sortOrder: GallerySortOrder = .newestFirst
        @State private var gridStyle: GalleryGridStyle = .square
        @State private var searchText = ""

        var body: some View {
            GalleryNavigationContainerView(
                isRecordsEmpty: false,
                isSelecting: false,
                areAllSelected: false,
                title: String(localized: "图库"),
                subtitle: "2026年12月",
                sortOrder: sortOrder,
                gridStyle: gridStyle,
                searchText: searchText,
                onSearchTextChanged: { searchText = $0 },
                onSelectSortOrder: { sortOrder = $0 },
                onSelectGridStyle: { gridStyle = $0 },
                onOpenTagManager: {},
                onEnterSelectionMode: {},
                onExitSelectionMode: {},
                onToggleSelectAll: {},
                onViewerPresentationChanged: { _ in }
            ) {
                Color(.systemBackground)
                    .ignoresSafeArea()
            }
            .ignoresSafeArea()
        }
    }

    #Preview("浅色") {
        GalleryNavigationContainerPreviewHost()
            .preferredColorScheme(.light)
    }

    #Preview("深色") {
        GalleryNavigationContainerPreviewHost()
            .preferredColorScheme(.dark)
    }
#endif
