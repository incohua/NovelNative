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
