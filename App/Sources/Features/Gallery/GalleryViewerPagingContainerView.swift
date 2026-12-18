import NovelCore
import Nuke
import UIKit

private final class GalleryViewerPagingFlowLayout: UICollectionViewFlowLayout {
    private var deletingIndexPaths: Set<IndexPath> = []
    private var insertingIndexPaths: Set<IndexPath> = []

    override func prepare(forCollectionViewUpdates updateItems: [UICollectionViewUpdateItem]) {
        super.prepare(forCollectionViewUpdates: updateItems)
        deletingIndexPaths = Set(
            updateItems.compactMap { updateItem in
                updateItem.updateAction == .delete ? updateItem.indexPathBeforeUpdate : nil
            }
        )
        insertingIndexPaths = Set(
            updateItems.compactMap { updateItem in
                updateItem.updateAction == .insert ? updateItem.indexPathAfterUpdate : nil
            }
        )
    }

    override func initialLayoutAttributesForAppearingItem(
        at itemIndexPath: IndexPath
    ) -> UICollectionViewLayoutAttributes? {
        guard
            let attributes = super.initialLayoutAttributesForAppearingItem(at: itemIndexPath)?.copy()
                as? UICollectionViewLayoutAttributes
        else {
            return nil
        }
        if insertingIndexPaths.contains(itemIndexPath) {
            attributes.alpha = 0
            if !UIAccessibility.isReduceMotionEnabled {
                attributes.transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
            }
        }
        return attributes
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
        insertingIndexPaths.removeAll()
    }
}

/// 图库全屏大图横向分页原生 UIKit 容器：
/// 支持局部删除（`deleteItems`）与撤销恢复局部插入（`insertItems`）动画，以及 ±2 页前瞻 Nuke 预解码。
final class GalleryViewerPagingContainerView: UIView,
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

        let canAnimateBatch =
            structureChanged
            && hasLoadedInitialItems
            && window != nil
            && bounds.width > 0
            && !newItems.isEmpty
            && !oldItems.isEmpty
        let deletedIndices =
            (canAnimateBatch && newItems.count < oldItems.count)
            ? GalleryViewerDeletionDiff.deletedIndices(
                from: oldItems.map(\.id),
                to: newItems.map(\.id)
            )
            : nil
        let insertedIndices =
            (canAnimateBatch && newItems.count > oldItems.count)
            ? GalleryViewerDeletionDiff.insertedIndices(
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
            applyIncrementalBatchUpdate(
                newItems: newItems,
                oldItemCount: oldItems.count,
                structureVersion: structureVersion,
                resolvedIndex: resolvedIndex,
                didChangeCurrentID: oldCurrentID != newCurrentID,
                isInsertion: false,
                changedIndices: deletedIndices
            )
            return
        }

        if let insertedIndices {
            applyIncrementalBatchUpdate(
                newItems: newItems,
                oldItemCount: oldItems.count,
                structureVersion: structureVersion,
                resolvedIndex: resolvedIndex,
                didChangeCurrentID: oldCurrentID != newCurrentID,
                isInsertion: true,
                changedIndices: insertedIndices
            )
            return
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

    private func applyIncrementalBatchUpdate(
        newItems: [GalleryItem],
        oldItemCount: Int,
        structureVersion: UInt64,
        resolvedIndex: Int,
        didChangeCurrentID: Bool,
        isInsertion: Bool,
        changedIndices: [Int]
    ) {
        lastStructureVersion = structureVersion
        hasLoadedInitialItems = true
        currentIndex = resolvedIndex
        if didChangeCurrentID {
            sessionState.isZoomed = false
        }

        if UIAccessibility.isReduceMotionEnabled || collectionView.numberOfItems(inSection: 0) != oldItemCount {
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

        let indexPaths = changedIndices.map { IndexPath(item: $0, section: 0) }
        batchUpdateGeneration &+= 1
        let generation = batchUpdateGeneration
        hasPositionedInitialPage = true
        collectionView.performBatchUpdates(
            {
                self.items = newItems
                if isInsertion {
                    self.collectionView.insertItems(at: indexPaths)
                } else {
                    self.collectionView.deleteItems(at: indexPaths)
                }
            },
            completion: { [weak self] _ in
                guard let self, self.batchUpdateGeneration == generation else { return }
                self.collectionView.isScrollEnabled = self.items.count > 1
                if !self.collectionView.isDragging && !self.collectionView.isDecelerating,
                    self.items.indices.contains(self.currentIndex)
                {
                    self.alignContentOffset(to: self.currentIndex, animated: isInsertion)
                }
            }
        )
        prefetchAdjacentPages(around: resolvedIndex)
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
        sessionState.zoomTargetRecordID = items[clampedPage].id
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
