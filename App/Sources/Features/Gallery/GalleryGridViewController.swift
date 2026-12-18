import CHTCollectionViewWaterfallLayout
import NovelCore
import Nuke
import SwiftUI
import UIKit

final class GalleryGridViewController: UIViewController,
    UICollectionViewDelegate,
    CHTCollectionViewDelegateWaterfallLayout,
    UICollectionViewDataSourcePrefetching,
    UIGestureRecognizerDelegate
{

    let model: GalleryModel
    let selectionFeedback = UISelectionFeedbackGenerator()
    let mediumImpactFeedback = UIImpactFeedbackGenerator(style: .medium)
    let notificationFeedback = UINotificationFeedbackGenerator()
    let prefetcher = ImagePrefetcher(
        pipeline: GalleryImagePipeline.shared,
        destination: .memoryCache,
        maxConcurrentRequestCount: 4
    )
    private let viewerPrewarmer = ImagePrefetcher(
        pipeline: GalleryImagePipeline.shared,
        destination: .memoryCache,
        maxConcurrentRequestCount: 2
    )

    lazy var pinchGesture: UIPinchGestureRecognizer = {
        let gesture = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        gesture.delegate = self
        return gesture
    }()

    lazy var dragSelectPanGesture: UIPanGestureRecognizer = {
        let gesture = UIPanGestureRecognizer(target: self, action: #selector(handleDragSelectPan(_:)))
        gesture.maximumNumberOfTouches = 1
        gesture.isEnabled = false
        gesture.delegate = self
        return gesture
    }()

    lazy var collectionView: UICollectionView = {
        let view = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
        view.backgroundColor = .clear
        view.alwaysBounceVertical = true
        // 顶部与底部均由 SwiftUI 安全区探针精确下发，关闭 UIKit 自动叠加以防重复缩进或丢失顶部安全区
        view.contentInsetAdjustmentBehavior = .never
        view.delegate = self
        view.prefetchDataSource = self
        view.register(
            GalleryCollectionViewCell.self,
            forCellWithReuseIdentifier: GalleryCollectionViewCell.reuseIdentifier
        )
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    lazy var dataSource: UICollectionViewDiffableDataSource<String, UUID> = {
        let source = UICollectionViewDiffableDataSource<String, UUID>(collectionView: collectionView) {
            [weak self] collectionView, indexPath, itemID in
            guard
                let self,
                let cell = collectionView.dequeueReusableCell(
                    withReuseIdentifier: GalleryCollectionViewCell.reuseIdentifier,
                    for: indexPath
                ) as? GalleryCollectionViewCell,
                let item = self.itemsByID[itemID]
            else {
                return UICollectionViewCell()
            }
            cell.contentView.layer.removeAllAnimations()
            cell.contentView.transform = .identity
            cell.contentView.alpha = 1
            cell.layer.zPosition = 0
            cell.configure(
                item: item,
                isSelecting: self.isSelecting,
                isSelected: self.selectedIDs.contains(itemID),
                imageFiles: self.model.imageFiles,
                thumbnailMaxPixelSize: self.thumbnailMaxPixelSize(for: item)
            )
            return cell
        }

        return source
    }()

    private static let gridSectionID = "gallery"

    private(set) var items: [GalleryItem] = []
    private(set) var itemsByID: [UUID: GalleryItem] = [:]
    private var selectedFilter: GalleryFilter = .all
    private var selectedCustomTags: Set<String> = []
    private var selectedRecipeFilter: GalleryRecipeFilter?
    private var sortOrder: GallerySortOrder = .newestFirst
    private var gridStyle: GalleryGridStyle = .square
    private(set) var gridZoomLevel: GalleryGridZoomLevel = .standard
    private(set) var isSelecting = false
    private(set) var selectedIDs: Set<UUID> = []
    private(set) var copiedTagsCount = 0
    private(set) var additionalTopInset: CGFloat = 0
    private(set) var additionalBottomInset: CGFloat = 0
    private var pendingBottomInset: CGFloat = 0
    private var hasPositionedInitialTopInset = false
    var hasUserScrolled = false
    private var hasAppliedInitialSnapshot = false
    private var lastAppliedStructureVersion: UInt64 = .max
    private var lastAppliedContentMutationVersion: UInt64 = .max

    private(set) var onGridZoomLevelChanged: (GalleryGridZoomLevel) -> Void = { _ in }
    private(set) var onVisibleDateRangeChanged: (ClosedRange<Date>?) -> Void = { _ in }
    private(set) var onToggleSelection: (UUID) -> Void = { _ in }
    private(set) var onApplySelectionRange: (UUID, UUID, Set<UUID>, Bool) -> Bool = { _, _, _, _ in false }
    private(set) var onToggleFavorite: (UUID) -> Void = { _ in }
    private(set) var onEditTags: (UUID) -> Void = { _ in }
    private(set) var onCopyTags: (GalleryItem) -> Void = { _ in }
    private(set) var onPasteTags: (UUID) -> Void = { _ in }
    private(set) var onSaveStylePreset: (GalleryRecord) -> Void = { _ in }
    private(set) var onShowMetadata: (GalleryRecord) -> Void = { _ in }
    private(set) var onApplySameStyle: (GalleryRecord) -> Void = { _ in }
    private(set) var onOpenRefine: (GalleryRecord) -> Void = { _ in }
    private(set) var supportsImg2Img = true
    private(set) var supportsImageTools = true
    private(set) var onOpenArtworkAction: ((GalleryRecord, GalleryArtworkCreationAction) -> Void)?
    private(set) var onImg2Prompt: (GalleryRecord) -> Void = { _ in }
    private(set) var onLocalUpscale: (GalleryRecord) -> Void = { _ in }
    private(set) var onDeleteRecord: (UUID) -> Void = { _ in }
    private(set) var onViewerPresentationChanged: (Bool) -> Void = { _ in }

    var isContextMenuInteractionActive = false
    var pendingContextMenuAction: (() -> Void)?

    // 双指缩放与滚动锚点状态
    var isPinching = false
    var activePinchAnchorItemID: UUID?
    var activePinchAnchorViewportY: CGFloat?
    var pendingAnchorItemID: UUID?
    var pendingAnchorViewportY: CGFloat?

    // 可见日期范围上报状态：同一帧内的多次触发合并为一次，按天粒度去重避免滚动同天百张图反复刷新 SwiftUI
    var isVisibleDateRangeReportScheduled = false
    var lastReportedVisibleDayRange: ClosedRange<Date>?
    var hasReportedVisibleDateRange = false

    // 多选态横滑连选与边缘自动滚屏状态
    var isDragSelecting = false
    var pendingDragAnchorItemID: UUID?
    var dragAnchorItemID: UUID?
    var dragBaselineSelection: Set<UUID> = []
    var dragTargetSelecting = true
    var dragLastHoveredItemID: UUID?
    var dragLastTouchPointInView: CGPoint = .zero
    var autoScrollVelocity: CGFloat = 0
    var autoScrollDisplayLink: CADisplayLink?
    var lastAutoScrollTimestamp: CFTimeInterval = 0

    init(model: GalleryModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    deinit {
        prefetcher.stopPrefetching()
        viewerPrewarmer.stopPrefetching()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        // 向父级宿主控制器与导航控制器注册主滚动视图，原生驱动 iOS 26 搜索抽屉、底栏随滚收起与柔光边缘效果
        registerContentScrollViewWithAncestors()
        collectionView.addGestureRecognizer(pinchGesture)
        collectionView.addGestureRecognizer(dragSelectPanGesture)
        dragSelectPanGesture.isEnabled = isSelecting
        updateContentInsets(animated: false)
        _ = dataSource
        if !hasAppliedInitialSnapshot && !items.isEmpty {
            applySnapshot(reconfiguring: [], animating: false)
        }
        registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (self: Self, _: UITraitCollection) in
            if self.gridStyle == .aspect {
                self.collectionView.setCollectionViewLayout(self.makeAspectLayout(), animated: false)
            }
            self.collectionView.collectionViewLayout.invalidateLayout()
        }
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        if isViewLoaded {
            registerContentScrollViewWithAncestors()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        registerContentScrollViewWithAncestors()
        let isViewerActive = (navigationController?.topViewController is any GalleryViewerPresentingController)
        if !isViewerActive && abs(additionalBottomInset - pendingBottomInset) > 0.5 {
            additionalBottomInset = pendingBottomInset
            updateContentInsets(animated: false)
        }
    }

    private func registerContentScrollViewWithAncestors() {
        setContentScrollView(collectionView)
        var ancestor = parent
        while let current = ancestor, !(current is UINavigationController) {
            current.setContentScrollView(collectionView)
            ancestor = current.parent
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // 首次进入或系统调整导航/搜索栏期间，若用户尚未手动滚动，确保网格首行始终紧贴安全区下沿不被顶部抽屉遮挡
        if !hasUserScrolled && additionalTopInset > 0 && !collectionView.isTracking {
            let expectedTopY = -additionalTopInset
            if abs(collectionView.contentOffset.y - expectedTopY) > 1 {
                collectionView.contentOffset = CGPoint(
                    x: collectionView.contentOffset.x,
                    y: expectedTopY
                )
            }
        }
        scheduleVisibleDateRangeReport()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        endDragSelection()
        endPinchSession()
    }

    func applyUpdate(_ state: GalleryGridState) {
        onGridZoomLevelChanged = state.onGridZoomLevelChanged
        onVisibleDateRangeChanged = state.onVisibleDateRangeChanged
        onToggleSelection = state.onToggleSelection
        onApplySelectionRange = state.onApplySelectionRange
        onToggleFavorite = state.onToggleFavorite
        onEditTags = state.onEditTags
        onCopyTags = state.onCopyTags
        onPasteTags = state.onPasteTags
        onSaveStylePreset = state.onSaveStylePreset
        onShowMetadata = state.onShowMetadata
        onApplySameStyle = state.onApplySameStyle
        onOpenRefine = state.onOpenRefine
        supportsImg2Img = state.supportsImg2Img
        supportsImageTools = state.supportsImageTools
        onOpenArtworkAction = state.onOpenArtworkAction
        onImg2Prompt = state.onImg2Prompt
        onLocalUpscale = state.onLocalUpscale
        onDeleteRecord = state.onDeleteRecord
        onViewerPresentationChanged = state.onViewerPresentationChanged
        copiedTagsCount = state.copiedTagsCount

        pendingBottomInset = state.additionalBottomInset
        let isViewerActive = (navigationController?.topViewController is any GalleryViewerPresentingController)
        // 大图浏览期间 RootView 会隐藏底栏导致 additionalBottomInset 骤减；冻结缩小量避免底部末行图片被滚动钳位错位
        let effectiveBottomInset =
            (isViewerActive && state.additionalBottomInset < additionalBottomInset)
            ? additionalBottomInset
            : state.additionalBottomInset

        let topInsetChanged = abs(additionalTopInset - state.additionalTopInset) > 0.5
        let bottomInsetChanged = abs(additionalBottomInset - effectiveBottomInset) > 0.5
        if topInsetChanged || bottomInsetChanged {
            additionalTopInset = state.additionalTopInset
            additionalBottomInset = effectiveBottomInset
            if isViewLoaded {
                updateContentInsets(animated: hasPositionedInitialTopInset)
            }
        }

        let oldItems = items
        let oldItemsByID = itemsByID
        let oldZoomLevel = gridZoomLevel
        let oldGridStyle = gridStyle
        let oldSortOrder = sortOrder
        let oldFilter = selectedFilter
        let oldCustomTags = selectedCustomTags
        let oldRecipeFilter = selectedRecipeFilter
        let oldIsSelecting = isSelecting
        let oldSelectedIDs = selectedIDs

        let zoomLevelChanged = oldZoomLevel != state.gridZoomLevel
        let gridStyleChanged = oldGridStyle != state.gridStyle
        let sortOrderChanged = oldSortOrder != state.sortOrder
        let filterChanged =
            oldFilter != state.selectedFilter
            || oldCustomTags != state.selectedCustomTags
            || oldRecipeFilter != state.selectedRecipeFilter
        let selectionModeChanged = oldIsSelecting != state.isSelecting
        let selectionSetChanged = oldSelectedIDs != state.selectedIDs
        let structureVersionUnchanged =
            hasAppliedInitialSnapshot
            && lastAppliedStructureVersion == state.structureVersion
            && !zoomLevelChanged
            && !gridStyleChanged
            && !sortOrderChanged
            && !filterChanged

        // O(|changed|) 增量快路径：收藏、改标签、多选勾选等未改变顺序结构的操作，跳过 O(N) 全量展开与比对
        if structureVersionUnchanged {
            isSelecting = state.isSelecting
            selectedIDs = state.selectedIDs

            let contentVersionChanged = lastAppliedContentMutationVersion != state.contentMutationVersion
            var mutatedIDs: Set<UUID> = []
            if contentVersionChanged {
                lastAppliedContentMutationVersion = state.contentMutationVersion
                mutatedIDs = state.lastMutatedItemIDs
                for id in mutatedIDs {
                    if let record = model.record(for: id) {
                        itemsByID[id] = GalleryItem(record: record)
                    }
                }
            }

            guard isViewLoaded else { return }

            dragSelectPanGesture.isEnabled = isSelecting
            if !isSelecting && isDragSelecting {
                endDragSelection()
            }

            if selectionModeChanged || selectionSetChanged || !mutatedIDs.isEmpty {
                refreshVisibleCells(
                    matching: (selectionModeChanged || selectionSetChanged) ? nil : mutatedIDs,
                    animated: !isDragSelecting
                )
            }
            return
        }

        if isViewLoaded && hasAppliedInitialSnapshot && (zoomLevelChanged || gridStyleChanged)
            && pendingAnchorItemID == nil
        {
            captureTopVisibleAnchor()
        }

        let newItems = state.items
        let newItemsByID = Dictionary(uniqueKeysWithValues: newItems.map { ($0.id, $0) })

        var contentChangedIDs: [UUID] = []
        contentChangedIDs.reserveCapacity(newItems.count)
        for item in newItems {
            let id = item.id
            guard let oldItem = oldItemsByID[id] else {
                continue
            }
            if oldItem != item {
                contentChangedIDs.append(id)
            }
        }

        items = newItems
        itemsByID = newItemsByID
        gridZoomLevel = state.gridZoomLevel
        gridStyle = state.gridStyle
        sortOrder = state.sortOrder
        selectedFilter = state.selectedFilter
        selectedCustomTags = state.selectedCustomTags
        selectedRecipeFilter = state.selectedRecipeFilter
        isSelecting = state.isSelecting
        selectedIDs = state.selectedIDs
        lastAppliedStructureVersion = state.structureVersion
        lastAppliedContentMutationVersion = state.contentMutationVersion

        guard isViewLoaded else { return }

        dragSelectPanGesture.isEnabled = isSelecting
        if !isSelecting && isDragSelecting {
            endDragSelection()
        }

        let structureChanged = oldItems.map(\.id) != newItems.map(\.id)
        let reduceMotion = UIAccessibility.isReduceMotionEnabled

        if !hasAppliedInitialSnapshot {
            applySnapshot(reconfiguring: contentChangedIDs, animating: false)
        } else if sortOrderChanged || filterChanged {
            // 排序方向或筛选条件变化会大范围重排条目：回到顶部并以短促交叉淡化过渡，避免百张 Cell 跨列乱飞。
            let applyFilterOrSort = {
                UIView.performWithoutAnimation {
                    self.applySnapshot(reconfiguring: contentChangedIDs, animating: false)
                    self.collectionView.layoutIfNeeded()
                    self.collectionView.setContentOffset(
                        CGPoint(
                            x: self.collectionView.contentOffset.x,
                            y: -self.collectionView.adjustedContentInset.top
                        ),
                        animated: false
                    )
                }
            }
            UIView.transition(
                with: collectionView,
                duration: reduceMotion ? 0.15 : 0.18,
                options: [.transitionCrossDissolve, .allowUserInteraction],
                animations: applyFilterOrSort
            )
        } else if zoomLevelChanged || gridStyleChanged {
            // 切换列数（1 / 3 / 5 列）或网格样式（方形 / 原比例）：先无动画切换布局与恢复锚点，再交叉淡化避免新复用 Cell 从 (0,0) 斜飞。
            let applyLayoutTransition = {
                UIView.performWithoutAnimation {
                    self.collectionView.setCollectionViewLayout(self.makeLayout(), animated: false)
                    if structureChanged || !contentChangedIDs.isEmpty {
                        self.applySnapshot(reconfiguring: contentChangedIDs, animating: false)
                    }
                    self.collectionView.layoutIfNeeded()
                    self.restoreAnchorScrollPosition(animated: false)
                    self.upgradeVisibleCellThumbnails()
                }
            }
            UIView.transition(
                with: collectionView,
                duration: reduceMotion ? 0.15 : 0.22,
                options: [.transitionCrossDissolve, .allowUserInteraction],
                animations: applyLayoutTransition
            )
        } else if structureChanged {
            if reduceMotion {
                UIView.transition(
                    with: collectionView,
                    duration: 0.15,
                    options: [.transitionCrossDissolve, .allowUserInteraction]
                ) {
                    self.applySnapshot(reconfiguring: contentChangedIDs, animating: false)
                }
            } else {
                let deletingSnapshots = makeWaterfallDeletingSnapshotsIfNeeded(oldItems: oldItems, newItems: newItems)
                applySnapshot(reconfiguring: contentChangedIDs, animating: true)
                animateWaterfallDeletingSnapshots(deletingSnapshots)
            }
        } else if selectionModeChanged || selectionSetChanged || !contentChangedIDs.isEmpty {
            // 仅切换多选态、勾选集或角标元数据时，直接平滑刷新可见 Cell，避免全量 reconfigureItems 造成主线程卡顿与角标瞬闪
            let changedSet = Set(contentChangedIDs)
            refreshVisibleCells(
                matching: (selectionModeChanged || selectionSetChanged) ? nil : changedSet,
                animated: !isDragSelecting
            )
        }
        scheduleVisibleDateRangeReport()
    }

    private func applySnapshot(reconfiguring changedIDs: [UUID], animating shouldAnimate: Bool) {
        var snapshot = NSDiffableDataSourceSnapshot<String, UUID>()
        snapshot.appendSections([Self.gridSectionID])
        let itemIDs = items.map(\.id)
        snapshot.appendItems(itemIDs, toSection: Self.gridSectionID)
        let includedIDs = Set(itemIDs)
        let validReconfigureIDs = changedIDs.filter { includedIDs.contains($0) }
        if !validReconfigureIDs.isEmpty {
            snapshot.reconfigureItems(validReconfigureIDs)
        }
        dataSource.apply(snapshot, animatingDifferences: shouldAnimate) { [weak self] in
            self?.scheduleVisibleDateRangeReport()
        }
        hasAppliedInitialSnapshot = true
        scheduleVisibleDateRangeReport()
    }

    /// `CHTCollectionViewWaterfallLayout` 在 1.0.1 中为非 `open` 类无法覆写 `finalLayoutAttributesForDisappearingItem`，
    /// 因此在原比例瀑布流触发删除前对可见待删 Cell 截取独立快照，避免直接修改复用中的活 Cell 导致后续复用隐身或缩放错乱。
    private func makeWaterfallDeletingSnapshotsIfNeeded(
        oldItems: [GalleryItem],
        newItems: [GalleryItem]
    ) -> [UIView] {
        guard gridStyle == .aspect, newItems.count < oldItems.count else {
            return []
        }
        let remainingIDs = Set(newItems.map(\.id))
        var snapshots: [UIView] = []
        for item in oldItems where !remainingIDs.contains(item.id) {
            if let indexPath = dataSource.indexPath(for: item.id),
                let cell = collectionView.cellForItem(at: indexPath),
                !cell.bounds.isEmpty,
                let snapshot = cell.snapshotView(afterScreenUpdates: false)
            {
                snapshot.frame = cell.frame
                snapshot.isUserInteractionEnabled = false
                snapshot.layer.zPosition = -1
                snapshots.append(snapshot)
            }
        }
        return snapshots
    }

    private func animateWaterfallDeletingSnapshots(_ snapshots: [UIView]) {
        guard !snapshots.isEmpty else { return }
        for snapshot in snapshots {
            collectionView.addSubview(snapshot)
        }
        UIView.animate(
            withDuration: 0.25,
            delay: 0,
            options: [.curveEaseOut, .allowUserInteraction]
        ) {
            for snapshot in snapshots {
                snapshot.transform = CGAffineTransform(scaleX: 0.86, y: 0.86)
                snapshot.alpha = 0
            }
        } completion: { _ in
            for snapshot in snapshots {
                snapshot.removeFromSuperview()
            }
        }
    }

    func updateSelectedIDsForDrag(_ newSelection: Set<UUID>) {
        selectedIDs = newSelection
    }

    func refreshVisibleCells(matching targetIDs: Set<UUID>?, animated: Bool) {
        for indexPath in collectionView.indexPathsForVisibleItems {
            guard
                let id = dataSource.itemIdentifier(for: indexPath),
                targetIDs == nil || targetIDs?.contains(id) == true,
                let item = itemsByID[id],
                let cell = collectionView.cellForItem(at: indexPath) as? GalleryCollectionViewCell
            else {
                continue
            }
            cell.updatePresentation(
                item: item,
                isSelecting: isSelecting,
                isSelected: selectedIDs.contains(id),
                animated: animated
            )
        }
    }

    private func upgradeVisibleCellThumbnails() {
        for indexPath in collectionView.indexPathsForVisibleItems {
            guard
                let id = dataSource.itemIdentifier(for: indexPath),
                let item = itemsByID[id],
                let cell = collectionView.cellForItem(at: indexPath) as? GalleryCollectionViewCell
            else {
                continue
            }
            cell.configure(
                item: item,
                isSelecting: isSelecting,
                isSelected: selectedIDs.contains(id),
                imageFiles: model.imageFiles,
                thumbnailMaxPixelSize: thumbnailMaxPixelSize(for: item)
            )
        }
    }

    private func updateContentInsets(animated: Bool) {
        let previousTopInset = collectionView.contentInset.top
        let topDelta = additionalTopInset - previousTopInset
        let wasNearTop =
            !hasPositionedInitialTopInset
            || !hasUserScrolled
            || collectionView.contentOffset.y <= -previousTopInset + 2

        let applyInsets = {
            var contentInset = self.collectionView.contentInset
            contentInset.top = self.additionalTopInset
            contentInset.bottom = self.additionalBottomInset
            self.collectionView.contentInset = contentInset

            var indicatorInset = self.collectionView.verticalScrollIndicatorInsets
            indicatorInset.top = self.additionalTopInset
            indicatorInset.bottom = self.additionalBottomInset
            self.collectionView.verticalScrollIndicatorInsets = indicatorInset

            if !self.collectionView.isTracking && wasNearTop && abs(topDelta) > 0.5 {
                self.collectionView.contentOffset = CGPoint(
                    x: self.collectionView.contentOffset.x,
                    y: -self.additionalTopInset
                )
            }
        }

        let isActivelyScrolling =
            collectionView.isDragging || collectionView.isDecelerating || collectionView.isTracking
        let shouldAnimate =
            animated
            && !isActivelyScrolling
            && hasPositionedInitialTopInset
            && view.window != nil
            && collectionView.bounds.height > 0
            && abs(topDelta) > 0.5

        if additionalTopInset > 0 {
            hasPositionedInitialTopInset = true
        }

        if shouldAnimate {
            let duration: TimeInterval = UIAccessibility.isReduceMotionEnabled ? 0.15 : 0.28
            UIView.animate(
                withDuration: duration,
                delay: 0,
                options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut],
                animations: applyInsets
            )
        } else {
            applyInsets()
        }
    }

    func prewarmFullImages(for targetItems: [GalleryItem], primaryFileName: String) {
        let requests = targetItems.map { item -> ImageRequest in
            var request = GalleryImagePipeline.fullImageRequest(
                fileName: item.fileName,
                imageFiles: model.imageFiles
            )
            request.priority = item.fileName == primaryFileName ? .veryHigh : .high
            return request
        }
        if !requests.isEmpty {
            viewerPrewarmer.startPrefetching(with: requests)
        }
    }

    /// 方形网格按短边铺满格宽（含宽高比裁切）计算所需最长边像素；原比例网格按单元格最长边实际像素取档。
    func thumbnailMaxPixelSize(for item: GalleryItem) -> Int {
        let width = collectionView.bounds.width
        let columnWidth = GalleryAspectGridMetrics.columnWidth(
            containerWidth: max(width, 320),
            columnCount: gridZoomLevel.columnCount(for: width)
        )
        let scale = resolvedDisplayScale
        switch gridStyle {
        case .square:
            return GalleryAspectGridMetrics.squareThumbnailPixelSize(
                itemSide: columnWidth,
                width: item.width,
                height: item.height,
                displayScale: scale
            )
        case .aspect:
            return GalleryAspectGridMetrics.thumbnailPixelSize(
                columnWidth: columnWidth,
                heightRatio: GalleryAspectGridMetrics.heightRatio(width: item.width, height: item.height),
                displayScale: scale
            )
        }
    }

    // MARK: - Layout

    private func makeLayout() -> UICollectionViewLayout {
        switch gridStyle {
        case .square:
            makeSquareLayout()
        case .aspect:
            makeAspectLayout()
        }
    }

    /// 原比例网格：瀑布流布局，Regular 宽与顶部筛选条对齐 16pt 边距与 6pt 间距，Compact 维持紧致 2pt 全出血墙。
    private func makeAspectLayout() -> UICollectionViewLayout {
        let isRegular = traitCollection.horizontalSizeClass == .regular
        let spacing: CGFloat = isRegular ? 6 : GalleryAspectGridMetrics.spacing
        let horizontalInset: CGFloat = isRegular ? 16 : 0
        let layout = CHTCollectionViewWaterfallLayout()
        layout.minimumColumnSpacing = spacing
        layout.minimumInteritemSpacing = spacing
        layout.sectionInset = UIEdgeInsets(
            top: isRegular ? 4 : 2,
            left: horizontalInset,
            bottom: 12,
            right: horizontalInset
        )
        return layout
    }

    private func makeSquareLayout() -> UICollectionViewLayout {
        AnimatedSquareCompositionalLayout { [weak self] _, environment in
            let zoomLevel = self?.gridZoomLevel ?? .standard
            let isRegular = environment.traitCollection.horizontalSizeClass == .regular
            let horizontalInset: CGFloat = isRegular ? 16 : 0
            let interItemSpacing: CGFloat = isRegular ? 6 : 2
            let containerWidth = max(environment.container.effectiveContentSize.width, 320)
            let availableWidth = max(containerWidth - horizontalInset * 2, 1)
            let columnCount = zoomLevel.columnCount(for: availableWidth)
            let totalHorizontalSpacing = interItemSpacing * CGFloat(columnCount - 1)
            let itemSide = max(1, (availableWidth - totalHorizontalSpacing) / CGFloat(columnCount))

            let itemSize = NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1.0 / CGFloat(columnCount)),
                heightDimension: .absolute(itemSide)
            )
            let item = NSCollectionLayoutItem(layoutSize: itemSize)

            let groupSize = NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1.0),
                heightDimension: .absolute(itemSide)
            )
            let group = NSCollectionLayoutGroup.horizontal(
                layoutSize: groupSize,
                repeatingSubitem: item,
                count: columnCount
            )
            group.interItemSpacing = .fixed(interItemSpacing)

            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = interItemSpacing
            section.contentInsets = NSDirectionalEdgeInsets(
                top: isRegular ? 4 : 2,
                leading: horizontalInset,
                bottom: 12,
                trailing: horizontalInset
            )
            return section
        }
    }
}

/// 方形网格布局子类：在条目删除时赋予缩小 + 淡出的柔和退场属性，与原比例瀑布流保持一致的连续动效。
private final class AnimatedSquareCompositionalLayout: UICollectionViewCompositionalLayout {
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
