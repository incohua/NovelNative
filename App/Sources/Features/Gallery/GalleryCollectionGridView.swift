import CHTCollectionViewWaterfallLayout
import NovelCore
import Nuke
import SwiftUI
import UIKit

/// 基于原生 UIKit `UICollectionView` 的图库相册网格容器：
/// 集成自适应 CompositionalLayout、双指缩放切换网格密度、多选态横滑连选与边缘自动滚屏、
/// DiffableDataSource + `reconfigureItems` 原地徽标刷新、`ImagePrefetcher` 滚动预解码、
/// 原生 `UIContextMenuConfiguration` 与 iOS 26 动态 Zoom 全屏转场。
struct GalleryCollectionGridView: UIViewControllerRepresentable {
    let model: GalleryModel
    let items: [GalleryItem]
    var structureVersion: UInt64 = 0
    var contentMutationVersion: UInt64 = 0
    var lastMutatedItemIDs: Set<UUID> = []
    let selectedFilter: GalleryFilter
    let selectedCustomTags: Set<String>
    var selectedRecipeFilter: GalleryRecipeFilter? = nil
    let sortOrder: GallerySortOrder
    let gridStyle: GalleryGridStyle
    let gridZoomLevel: GalleryGridZoomLevel
    let isSelecting: Bool
    let selectedIDs: Set<UUID>
    let copiedTagsCount: Int
    let additionalTopInset: CGFloat
    let additionalBottomInset: CGFloat
    let onGridZoomLevelChanged: (GalleryGridZoomLevel) -> Void
    let onVisibleDateRangeChanged: (ClosedRange<Date>?) -> Void
    let onToggleSelection: (UUID) -> Void
    let onApplySelectionRange: (UUID, UUID, Set<UUID>, Bool) -> Bool
    let onToggleFavorite: (UUID) -> Void
    let onEditTags: (UUID) -> Void
    let onCopyTags: (GalleryItem) -> Void
    let onPasteTags: (UUID) -> Void
    let onSaveStylePreset: (GalleryRecord) -> Void
    let onShowMetadata: (GalleryRecord) -> Void
    let onApplySameStyle: (GalleryRecord) -> Void
    let onOpenRefine: (GalleryRecord) -> Void
    var supportsImg2Img = true
    var supportsImageTools = true
    var onOpenArtworkAction: ((GalleryRecord, GalleryArtworkCreationAction) -> Void)? = nil
    let onImg2Prompt: (GalleryRecord) -> Void
    var onLocalUpscale: (GalleryRecord) -> Void = { _ in }
    let onDeleteRecord: (UUID) -> Void
    let onViewerPresentationChanged: (Bool) -> Void

    func makeUIViewController(context: Context) -> UIViewController {
        let controller = GalleryGridViewController(model: model)
        controller.applyUpdate(makeState())
        return controller
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        guard let controller = uiViewController as? GalleryGridViewController else { return }
        controller.applyUpdate(makeState())
    }

    private func makeState() -> GalleryGridState {
        GalleryGridState(
            items: items,
            structureVersion: structureVersion,
            contentMutationVersion: contentMutationVersion,
            lastMutatedItemIDs: lastMutatedItemIDs,
            selectedFilter: selectedFilter,
            selectedCustomTags: selectedCustomTags,
            selectedRecipeFilter: selectedRecipeFilter,
            sortOrder: sortOrder,
            gridStyle: gridStyle,
            gridZoomLevel: gridZoomLevel,
            isSelecting: isSelecting,
            selectedIDs: selectedIDs,
            copiedTagsCount: copiedTagsCount,
            additionalTopInset: additionalTopInset,
            additionalBottomInset: additionalBottomInset,
            onGridZoomLevelChanged: onGridZoomLevelChanged,
            onVisibleDateRangeChanged: onVisibleDateRangeChanged,
            onToggleSelection: onToggleSelection,
            onApplySelectionRange: onApplySelectionRange,
            onToggleFavorite: onToggleFavorite,
            onEditTags: onEditTags,
            onCopyTags: onCopyTags,
            onPasteTags: onPasteTags,
            onSaveStylePreset: onSaveStylePreset,
            onShowMetadata: onShowMetadata,
            onApplySameStyle: onApplySameStyle,
            onOpenRefine: onOpenRefine,
            supportsImg2Img: supportsImg2Img,
            supportsImageTools: supportsImageTools,
            onOpenArtworkAction: onOpenArtworkAction,
            onImg2Prompt: onImg2Prompt,
            onLocalUpscale: onLocalUpscale,
            onDeleteRecord: onDeleteRecord,
            onViewerPresentationChanged: onViewerPresentationChanged
        )
    }
}

struct GalleryGridState {
    let items: [GalleryItem]
    let structureVersion: UInt64
    let contentMutationVersion: UInt64
    let lastMutatedItemIDs: Set<UUID>
    let selectedFilter: GalleryFilter
    let selectedCustomTags: Set<String>
    let selectedRecipeFilter: GalleryRecipeFilter?
    let sortOrder: GallerySortOrder
    let gridStyle: GalleryGridStyle
    let gridZoomLevel: GalleryGridZoomLevel
    let isSelecting: Bool
    let selectedIDs: Set<UUID>
    let copiedTagsCount: Int
    let additionalTopInset: CGFloat
    let additionalBottomInset: CGFloat
    let onGridZoomLevelChanged: (GalleryGridZoomLevel) -> Void
    let onVisibleDateRangeChanged: (ClosedRange<Date>?) -> Void
    let onToggleSelection: (UUID) -> Void
    let onApplySelectionRange: (UUID, UUID, Set<UUID>, Bool) -> Bool
    let onToggleFavorite: (UUID) -> Void
    let onEditTags: (UUID) -> Void
    let onCopyTags: (GalleryItem) -> Void
    let onPasteTags: (UUID) -> Void
    let onSaveStylePreset: (GalleryRecord) -> Void
    let onShowMetadata: (GalleryRecord) -> Void
    let onApplySameStyle: (GalleryRecord) -> Void
    let onOpenRefine: (GalleryRecord) -> Void
    let supportsImg2Img: Bool
    let supportsImageTools: Bool
    let onOpenArtworkAction: ((GalleryRecord, GalleryArtworkCreationAction) -> Void)?
    let onImg2Prompt: (GalleryRecord) -> Void
    var onLocalUpscale: (GalleryRecord) -> Void = { _ in }
    let onDeleteRecord: (UUID) -> Void
    let onViewerPresentationChanged: (Bool) -> Void
}

#if DEBUG
    #Preview {
        let app = AppModel(dependencies: .preview())
        GalleryCollectionGridView(
            model: app.gallery,
            items: app.gallery.filteredItems,
            selectedFilter: app.gallery.selectedFilter,
            selectedCustomTags: app.gallery.selectedCustomTags,
            sortOrder: app.gallery.displayPreferences.sortOrder,
            gridStyle: app.gallery.displayPreferences.gridStyle,
            gridZoomLevel: app.gallery.gridZoomLevel,
            isSelecting: false,
            selectedIDs: [],
            copiedTagsCount: 0,
            additionalTopInset: 0,
            additionalBottomInset: 0,
            onGridZoomLevelChanged: { _ in },
            onVisibleDateRangeChanged: { _ in },
            onToggleSelection: { _ in },
            onApplySelectionRange: { _, _, _, _ in false },
            onToggleFavorite: { _ in },
            onEditTags: { _ in },
            onCopyTags: { _ in },
            onPasteTags: { _ in },
            onSaveStylePreset: { _ in },
            onShowMetadata: { _ in },
            onApplySameStyle: { _ in },
            onOpenRefine: { _ in },
            onImg2Prompt: { _ in },
            onDeleteRecord: { _ in },
            onViewerPresentationChanged: { _ in }
        )
    }
#endif
