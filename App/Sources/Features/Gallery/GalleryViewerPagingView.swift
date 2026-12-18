import NovelCore
import SwiftUI
import UIKit

/// 原生 UIKit 横向分页大图容器桥接层：
/// 具体 `UICollectionView` 与预取/局部增删动画逻辑独立承载于 `GalleryViewerPagingContainerView.swift`。
struct GalleryViewerPagingView: UIViewRepresentable {
    let items: [GalleryItem]
    let structureVersion: UInt64
    var navigationVersion: Int = 0
    let imageFiles: any GalleryImageFileStore
    let sessionState: GalleryViewerSessionState
    let onSingleTap: () -> Void
    var onSwipeUp: () -> Void = {}

    func makeUIView(context: Context) -> UIView {
        let container = GalleryViewerPagingContainerView(
            imageFiles: imageFiles,
            sessionState: sessionState,
            onSingleTap: onSingleTap,
            onSwipeUp: onSwipeUp
        )
        container.update(
            items: items,
            structureVersion: structureVersion,
            targetID: sessionState.zoomTargetRecordID ?? sessionState.currentRecordID
        )
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        guard let container = uiView as? GalleryViewerPagingContainerView else { return }
        _ = navigationVersion
        container.onSingleTap = onSingleTap
        container.onSwipeUp = onSwipeUp
        // 读取 @ObservationIgnored 的 zoomTargetRecordID，避免停稳更新 currentRecordID 时多余回调 updateUIView
        container.update(
            items: items,
            structureVersion: structureVersion,
            targetID: sessionState.zoomTargetRecordID
        )
    }
}

/// 计算大图分页序列纯删除或纯插入（撤销恢复）场景下的局部下标列表，供批量动画复用并独立单测。
enum GalleryViewerDeletionDiff {
    /// 若 `newIDs` 是 `oldIDs` 的非空、严格更短的保序子序列，返回被删元素在 `oldIDs` 中的升序下标；否则返回 `nil`。
    static func deletedIndices(from oldIDs: [UUID], to newIDs: [UUID]) -> [Int]? {
        guard !newIDs.isEmpty, newIDs.count < oldIDs.count else {
            return nil
        }
        var deleted: [Int] = []
        deleted.reserveCapacity(oldIDs.count - newIDs.count)
        var newCursor = 0
        for (oldIndex, oldID) in oldIDs.enumerated() {
            if newCursor < newIDs.count && oldID == newIDs[newCursor] {
                newCursor += 1
            } else {
                deleted.append(oldIndex)
            }
        }
        guard newCursor == newIDs.count else {
            return nil
        }
        return deleted
    }

    /// 若 `oldIDs` 是 `newIDs` 的非空、严格更短的保序子序列（如撤销删除恢复），返回新插入元素在 `newIDs` 中的升序下标；否则返回 `nil`。
    static func insertedIndices(from oldIDs: [UUID], to newIDs: [UUID]) -> [Int]? {
        deletedIndices(from: newIDs, to: oldIDs)
    }
}

#if DEBUG
    #Preview {
        let app = AppModel(dependencies: .preview())
        GalleryViewerPagingView(
            items: app.gallery.filteredItems,
            structureVersion: app.gallery.gridStructureVersion,
            imageFiles: app.gallery.imageFiles,
            sessionState: GalleryViewerSessionState(),
            onSingleTap: {}
        )
        .background(.black)
    }
#endif
