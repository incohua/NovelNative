import NovelCore
import Nuke
import SwiftUI
import UIKit

/// 原生 UIKit 横向分页大图容器：
/// `UICollectionView` (`isPagingEnabled = true`) 复用 `GalleryViewerPageCell`，
/// 联动 `ImagePrefetcher` 以 `.normal` 优先级预解码相邻页高清位图；
/// 手指抬起仅更新 `@ObservationIgnored` 的 `zoomTargetRecordID`（零 SwiftUI 刷新），
/// 页面停稳后再同步 `currentRecordID` 与冲刷挂起的高清图升级，消除横滑掉帧。
struct GalleryViewerPagingView: UIViewRepresentable {
    let items: [GalleryItem]
    let structureVersion: UInt64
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

/// 计算大图分页序列纯删除场景下的被删下标列表，供局部批量删除动画复用并独立单测。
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
}

private final class GalleryViewerPagingFlowLayout: UICollectionViewFlowLayout {
    private var deletingIndexPaths: Set<IndexPath> = []

    override func prepare(forCollectionViewUpdates updateItems: [UICollectionViewUpdateItem]) {
        super.prepare(forCollectionViewUpdates: updateItems)
        deletingIndexPaths = Set(
            updateItems.compactMap { updateItem in
                updateItem.updateAction == .delete ? updateItem.indexPathBeforeUpdate : nil
            }
        )
    }

    override func finalLayoutAttributesForDisappearingItem(
        at itemIndexPath: IndexPath
    ) -> UICollectionViewLayoutAttributes? {
        guard
            let attributes = super.finalLayoutAttributesForDisappearingItem(at: itemIndexPath)?.copy()
                as? UICollectionViewLayoutAttributes
        else {
            return nil
        }
        if deletingIndexPaths.contains(itemIndexPath) {
            attributes.alpha = 0
            attributes.zIndex = -1
            if !UIAccessibility.isReduceMotionEnabled {
                attributes.transform = CGAffineTransform(scaleX: 0.86, y: 0.86)
            }
        }
        return attributes
    }

    override func finalizeCollectionViewUpdates() {
        super.finalizeCollectionViewUpdates()
        deletingIndexPaths.removeAll()
    }
}

private final class GalleryViewerPagingContainerView: UIView,
    UICollectionViewDataSource,
    UICollectionViewDelegateFlowLayout,
    UICollectionViewDataSourcePrefetching
{
    var onSingleTap: () -> Void
    var onSwipeUp: () -> Void

    private let imageFiles: any GalleryImageFileStore
    private let sessionState: GalleryViewerSessionState
    private let prefetcher = ImagePrefetcher(
        pipeline: GalleryImagePipeline.shared,
        destination: .memoryCache,
        maxConcurrentRequestCount: 3
    )

    private let flowLayout: GalleryViewerPagingFlowLayout = {
        let layout = GalleryViewerPagingFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0
        return layout
    }()

    private lazy var collectionView: UICollectionView = {
        let view = UICollectionView(frame: .zero, collectionViewLayout: flowLayout)
        view.backgroundColor = .clear
        view.isPagingEnabled = true
        view.showsHorizontalScrollIndicator = false
        view.showsVerticalScrollIndicator = false
        view.contentInsetAdjustmentBehavior = .never
        view.decelerationRate = .fast
        view.topEdgeEffect.isHidden = true
        view.bottomEdgeEffect.isHidden = true
        view.leftEdgeEffect.isHidden = true
        view.rightEdgeEffect.isHidden = true
        view.register(
            GalleryViewerPageCell.self,
            forCellWithReuseIdentifier: GalleryViewerPageCell.reuseIdentifier
        )
        view.dataSource = self
        view.delegate = self
        view.prefetchDataSource = self
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private var items: [GalleryItem] = []
    private var currentIndex = 0
    private var lastBoundsSize: CGSize = .zero
    private var lastStructureVersion: UInt64 = .max
    private var hasLoadedInitialItems = false
    private var hasPositionedInitialPage = false
    private var batchUpdateGeneration: UInt64 = 0
    private var activeNeighborRequestsByFileName: [String: ImageRequest] = [:]

    init(
        imageFiles: any GalleryImageFileStore,
        sessionState: GalleryViewerSessionState,
        onSingleTap: @escaping () -> Void,
        onSwipeUp: @escaping () -> Void
    ) {
        self.imageFiles = imageFiles
        self.sessionState = sessionState
        self.onSingleTap = onSingleTap
        self.onSwipeUp = onSwipeUp
        super.init(frame: .zero)
        backgroundColor = .clear

        addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: topAnchor),
            collectionView.leadingAnchor.constraint(
                equalTo: leadingAnchor,
                constant: -GalleryViewerPageCell.horizontalContentInset
            ),
            collectionView.trailingAnchor.constraint(
                equalTo: trailingAnchor,
                constant: GalleryViewerPageCell.horizontalContentInset
            ),
            collectionView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        sessionState.currentImageFrameInView = { [weak self] targetView in
            guard let self,
                self.items.indices.contains(self.currentIndex),
                let cell = self.collectionView.cellForItem(
                    at: IndexPath(item: self.currentIndex, section: 0)
                ) as? GalleryViewerPageCell
            else {
                return nil
            }
            return cell.currentImageFrame(in: targetView)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    deinit {
        prefetcher.stopPrefetching()
    }

    override func layoutSubviews() {
        let expectedPageSize = CGSize(
            width: bounds.width + GalleryViewerPageCell.interPageSpacing,
            height: bounds.height
        )
        if bounds.width > 0, bounds.height > 0, bounds.size != lastBoundsSize {
            flowLayout.itemSize = expectedPageSize
        }
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }

        if bounds.size != lastBoundsSize {
            lastBoundsSize = bounds.size
            flowLayout.itemSize = collectionView.bounds.size
            flowLayout.invalidateLayout()
            // 先定位到目标页偏移量再触发首帧布局，避免首帧短暂创建并闪现第 0 页
            alignContentOffset(to: currentIndex, animated: false)
            collectionView.layoutIfNeeded()
            alignContentOffset(to: currentIndex, animated: false)
            hasPositionedInitialPage = true
        } else if !hasPositionedInitialPage && !items.isEmpty {
            alignContentOffset(to: currentIndex, animated: false)
            collectionView.layoutIfNeeded()
            hasPositionedInitialPage = true
        }
    }

    func update(items newItems: [GalleryItem], structureVersion: UInt64, targetID: UUID?) {
        let structureChanged =
            !hasLoadedInitialItems
            || lastStructureVersion != structureVersion
            || items.count != newItems.count

        // O(1) 快路径：结构版本号未变且目标页就是当前页时直接返回，跳过全量 ID 映射与扫描
        if !structureChanged,
            items.indices.contains(currentIndex),
            targetID == nil || items[currentIndex].id == targetID
        {
            items = newItems
            return
        }

        let oldItems = items
        let oldCurrentID = oldItems.indices.contains(currentIndex) ? oldItems[currentIndex].id : nil

        let canAnimatePureDeletion =
            structureChanged
            && hasLoadedInitialItems
            && window != nil
            && bounds.width > 0
            && !newItems.isEmpty
            && newItems.count < oldItems.count
        let deletedIndices =
            canAnimatePureDeletion
            ? GalleryViewerDeletionDiff.deletedIndices(
                from: oldItems.map(\.id),
                to: newItems.map(\.id)
            )
            : nil

        guard !newItems.isEmpty else {
            items = newItems
            lastStructureVersion = structureVersion
            hasLoadedInitialItems = true
            collectionView.isScrollEnabled = false
            currentIndex = 0
            sessionState.isZoomed = false
            stopAdjacentPrefetching()
            if structureChanged {
                batchUpdateGeneration &+= 1
                collectionView.reloadData()
            }
            return
        }

        let resolvedIndex: Int
        if let targetID, let matchedIndex = newItems.firstIndex(where: { $0.id == targetID }) {
            resolvedIndex = matchedIndex
        } else {
            resolvedIndex = min(currentIndex, newItems.count - 1)
        }
        let newCurrentID = newItems[resolvedIndex].id

        if let deletedIndices {
            lastStructureVersion = structureVersion
            hasLoadedInitialItems = true
            currentIndex = resolvedIndex
            if oldCurrentID != newCurrentID {
                sessionState.isZoomed = false
            }

            if UIAccessibility.isReduceMotionEnabled {
                batchUpdateGeneration &+= 1
                items = newItems
                collectionView.isScrollEnabled = newItems.count > 1
                UIView.transition(
                    with: collectionView,
                    duration: 0.15,
                    options: [.transitionCrossDissolve, .allowUserInteraction]
                ) {
                    UIView.performWithoutAnimation {
                        self.collectionView.reloadData()
                        self.collectionView.layoutIfNeeded()
                        self.alignContentOffset(to: resolvedIndex, animated: false)
                        self.hasPositionedInitialPage = true
                    }
                }
                prefetchAdjacentPages(around: resolvedIndex)
                return
            }

            if collectionView.numberOfItems(inSection: 0) == oldItems.count {
                let deletedIndexPaths = deletedIndices.map { IndexPath(item: $0, section: 0) }
                batchUpdateGeneration &+= 1
                let generation = batchUpdateGeneration
                hasPositionedInitialPage = true
                collectionView.performBatchUpdates(
                    {
                        self.items = newItems
                        self.collectionView.deleteItems(at: deletedIndexPaths)
                    },
                    completion: { [weak self] _ in
                        guard let self, self.batchUpdateGeneration == generation else { return }
                        self.collectionView.isScrollEnabled = self.items.count > 1
                        if !self.collectionView.isDragging && !self.collectionView.isDecelerating,
                            self.items.indices.contains(self.currentIndex)
                        {
                            self.alignContentOffset(to: self.currentIndex, animated: false)
                        }
                    }
                )
                prefetchAdjacentPages(around: resolvedIndex)
                return
            }
        }

        items = newItems
        lastStructureVersion = structureVersion
        hasLoadedInitialItems = true
        collectionView.isScrollEnabled = newItems.count > 1

        if structureChanged {
            batchUpdateGeneration &+= 1
            currentIndex = resolvedIndex
            if oldCurrentID != newCurrentID {
                sessionState.isZoomed = false
            }
            collectionView.reloadData()
            if bounds.width > 0 {
                collectionView.layoutIfNeeded()
                alignContentOffset(to: resolvedIndex, animated: false)
                hasPositionedInitialPage = true
            } else {
                hasPositionedInitialPage = false
            }
            prefetchAdjacentPages(around: resolvedIndex)
            return
        }

        if resolvedIndex != currentIndex {
            currentIndex = resolvedIndex
            sessionState.isZoomed = false
            if bounds.width > 0 {
                alignContentOffset(to: resolvedIndex, animated: false)
            }
            prefetchAdjacentPages(around: resolvedIndex)
        }
    }

    // MARK: - UICollectionViewDataSource

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        items.count
    }

    func collectionView(
        _ collectionView: UICollectionView,
        cellForItemAt indexPath: IndexPath
    ) -> UICollectionViewCell {
        guard
            let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: GalleryViewerPageCell.reuseIdentifier,
                for: indexPath
            ) as? GalleryViewerPageCell
        else {
            return UICollectionViewCell()
        }
        let item = items[indexPath.item]
        let itemID = item.id
        cell.onSingleTap = { [weak self] in
            self?.onSingleTap()
        }
        cell.onSwipeUp = { [weak self] in
            self?.onSwipeUp()
        }
        cell.onZoomStateChanged = { [weak self] isZoomed in
            guard let self,
                (self.sessionState.zoomTargetRecordID ?? self.sessionState.currentRecordID) == itemID
            else {
                return
            }
            self.sessionState.isZoomed = isZoomed
        }
        cell.configure(item: item, imageFiles: imageFiles)
        return cell
    }

    // MARK: - UICollectionViewDelegateFlowLayout

    func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
        let size = collectionView.bounds.size
        guard size.width > 0, size.height > 0 else {
            return CGSize(width: 1, height: 1)
        }
        return size
    }

    // MARK: - UICollectionViewDelegate

    func collectionView(
        _ collectionView: UICollectionView,
        didEndDisplaying cell: UICollectionViewCell,
        forItemAt indexPath: IndexPath
    ) {
        (cell as? GalleryViewerPageCell)?.resetZoomIfNeeded()
    }

    func scrollViewWillEndDragging(
        _ scrollView: UIScrollView,
        withVelocity velocity: CGPoint,
        targetContentOffset: UnsafeMutablePointer<CGPoint>
    ) {
        let width = collectionView.bounds.width
        guard width > 0, !items.isEmpty else { return }
        let rawPage = Int((targetContentOffset.pointee.x / width).rounded())
        let clampedPage = min(max(rawPage, 0), items.count - 1)
        if currentIndex != clampedPage {
            currentIndex = clampedPage
            sessionState.isZoomed = false
        }
        // 仅更新 @ObservationIgnored 的 zoomTargetRecordID，确保减速初帧零 SwiftUI 刷新，同时下拉退场立即对齐目标 Cell
        sessionState.zoomTargetRecordID = items[clampedPage].id
        // 手指松开算出目标页即刻启动 ±2 前瞻预取，比停稳后再预取提前约 300ms
        prefetchAdjacentPages(around: clampedPage)
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        commitSettledPage()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            commitSettledPage()
        }
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        commitSettledPage()
    }

    // MARK: - UICollectionViewDataSourcePrefetching

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        let requests = indexPaths.compactMap { indexPath -> ImageRequest? in
            guard items.indices.contains(indexPath.item) else { return nil }
            return makePrefetchRequest(for: items[indexPath.item].fileName)
        }
        if !requests.isEmpty {
            prefetcher.startPrefetching(with: requests)
        }
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        let activeFileName = items.indices.contains(currentIndex) ? items[currentIndex].fileName : nil
        let requests = indexPaths.compactMap { indexPath -> ImageRequest? in
            guard items.indices.contains(indexPath.item) else { return nil }
            let fileName = items[indexPath.item].fileName
            if fileName == activeFileName || activeNeighborRequestsByFileName[fileName] != nil {
                return nil
            }
            return makePrefetchRequest(for: fileName)
        }
        if !requests.isEmpty {
            prefetcher.stopPrefetching(with: requests)
        }
    }

    // MARK: - Helpers

    private func commitSettledPage() {
        let width = collectionView.bounds.width
        guard width > 0, !items.isEmpty else { return }

        let rawPage = Int((collectionView.contentOffset.x / width).rounded())
        let clampedPage = min(max(rawPage, 0), items.count - 1)
        applySettledPage(clampedPage)
    }

    private func applySettledPage(_ page: Int) {
        guard items.indices.contains(page) else { return }
        let targetID = items[page].id

        if currentIndex != page {
            currentIndex = page
            sessionState.isZoomed = false
        }
        sessionState.zoomTargetRecordID = targetID
        if sessionState.currentRecordID != targetID {
            sessionState.currentRecordID = targetID
        }
        prefetchAdjacentPages(around: page)
    }

    private func alignContentOffset(to index: Int, animated: Bool) {
        let pageWidth = collectionView.bounds.width
        guard pageWidth > 0, items.indices.contains(index) else { return }
        let targetOffset = CGPoint(x: CGFloat(index) * pageWidth, y: 0)
        if collectionView.contentOffset != targetOffset {
            collectionView.setContentOffset(targetOffset, animated: animated)
        }
    }

    private func makePrefetchRequest(
        for fileName: String,
        priority: ImageRequest.Priority = .normal
    ) -> ImageRequest {
        var request = GalleryImagePipeline.fullImageRequest(
            fileName: fileName,
            imageFiles: imageFiles
        )
        request.priority = priority
        return request
    }

    private func prefetchAdjacentPages(around index: Int) {
        let prioritizedOffsets: [(offset: Int, priority: ImageRequest.Priority)] = [
            (-1, .high),
            (1, .high),
            (-2, .normal),
            (2, .normal),
        ]
        var nextByFileName: [String: ImageRequest] = [:]
        nextByFileName.reserveCapacity(prioritizedOffsets.count)
        for entry in prioritizedOffsets {
            let idx = index + entry.offset
            guard items.indices.contains(idx) else { continue }
            let fileName = items[idx].fileName
            if nextByFileName[fileName] == nil {
                nextByFileName[fileName] = makePrefetchRequest(for: fileName, priority: entry.priority)
            }
        }

        // 保留当前页与新相邻窗口内正在解码的任务，绝不误杀用户刚滑到的目标页预取任务
        let activeFileName = items.indices.contains(index) ? items[index].fileName : nil
        let requestsToStop = activeNeighborRequestsByFileName.compactMap { fileName, request -> ImageRequest? in
            if fileName == activeFileName || nextByFileName[fileName] != nil {
                return nil
            }
            return request
        }
        if !requestsToStop.isEmpty {
            prefetcher.stopPrefetching(with: requestsToStop)
        }

        let requestsToStart = nextByFileName.compactMap { fileName, request -> ImageRequest? in
            activeNeighborRequestsByFileName[fileName] == nil ? request : nil
        }
        activeNeighborRequestsByFileName = nextByFileName
        if !requestsToStart.isEmpty {
            prefetcher.startPrefetching(with: requestsToStart)
        }
    }

    private func stopAdjacentPrefetching() {
        if !activeNeighborRequestsByFileName.isEmpty {
            prefetcher.stopPrefetching(with: Array(activeNeighborRequestsByFileName.values))
            activeNeighborRequestsByFileName = [:]
        }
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
