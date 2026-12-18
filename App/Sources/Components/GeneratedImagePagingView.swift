import NovelCore
import Nuke
import SwiftUI
import UIKit

/// 生成页灯箱与多图浏览共享的纯 UIKit 横向分页缩放容器：
/// - 复用 `ZoomableScrollContainerView`，具备 16pt 页缝、`didEndDisplaying` 复位缩放、`isZoomed` 上报、
///   `currentImageFrame(in:)` 转场对齐框与 `±1` 相邻页 Nuke 内存预热；
/// - 基于稳定图像身份（`galleryRecordID` 或字节指纹）而非数组下标，删图时不会重置其余页缩放或错位。
struct GeneratedImagePagingView: UIViewRepresentable {
    let images: [GeneratedImage]
    let selectedIndex: Int
    let maxPixelSize: Int
    let onSelectIndex: (Int) -> Void
    let onSingleTap: () -> Void
    let onSwipeUp: () -> Void
    let onZoomStateChanged: (Bool) -> Void
    let onRegisterImageFrameProvider: ((@escaping (UIView) -> CGRect?) -> Void)?

    func makeUIView(context: Context) -> GeneratedImagePagingContainerView {
        let container = GeneratedImagePagingContainerView(
            maxPixelSize: maxPixelSize,
            onSelectIndex: onSelectIndex,
            onSingleTap: onSingleTap,
            onSwipeUp: onSwipeUp,
            onZoomStateChanged: onZoomStateChanged
        )
        onRegisterImageFrameProvider? { [weak container] targetView in
            container?.currentImageFrame(in: targetView)
        }
        container.update(images: images, selectedIndex: selectedIndex)
        return container
    }

    func updateUIView(_ uiView: GeneratedImagePagingContainerView, context: Context) {
        uiView.onSelectIndex = onSelectIndex
        uiView.onSingleTap = onSingleTap
        uiView.onSwipeUp = onSwipeUp
        uiView.onZoomStateChanged = onZoomStateChanged
        uiView.update(images: images, selectedIndex: selectedIndex)
    }
}

/// 生成图像的稳定身份键，避免 `ForEach(indices)` 删图下标错位。
nonisolated struct GeneratedImageStableID: Hashable, Sendable {
    let galleryRecordID: UUID?
    let contentFingerprint: String
    let seed: Int?

    init(image: GeneratedImage) {
        self.galleryRecordID = image.galleryRecordID
        self.contentFingerprint = DataImageView.fingerprint(for: image.data)
        self.seed = image.seed
    }
}

final class GeneratedImagePagingContainerView: UIView,
    UICollectionViewDataSource,
    UICollectionViewDelegateFlowLayout
{
    var onSelectIndex: (Int) -> Void
    var onSingleTap: () -> Void
    var onSwipeUp: () -> Void
    var onZoomStateChanged: (Bool) -> Void

    private let maxPixelSize: Int
    private let prefetcher = ImagePrefetcher(
        pipeline: GalleryImagePipeline.shared,
        destination: .memoryCache,
        maxConcurrentRequestCount: 2
    )

    private let flowLayout: UICollectionViewFlowLayout = {
        let layout = UICollectionViewFlowLayout()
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
            GeneratedImagePageCell.self,
            forCellWithReuseIdentifier: GeneratedImagePageCell.reuseIdentifier
        )
        view.dataSource = self
        view.delegate = self
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private var entries: [(id: GeneratedImageStableID, image: GeneratedImage)] = []
    private var currentIndex = 0
    private var lastBoundsSize: CGSize = .zero
    private var hasPositionedInitialPage = false
    private var isProgrammaticScroll = false

    init(
        maxPixelSize: Int,
        onSelectIndex: @escaping (Int) -> Void,
        onSingleTap: @escaping () -> Void,
        onSwipeUp: @escaping () -> Void,
        onZoomStateChanged: @escaping (Bool) -> Void
    ) {
        self.maxPixelSize = maxPixelSize
        self.onSelectIndex = onSelectIndex
        self.onSingleTap = onSingleTap
        self.onSwipeUp = onSwipeUp
        self.onZoomStateChanged = onZoomStateChanged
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
        } else if !hasPositionedInitialPage && !entries.isEmpty {
            alignContentOffset(to: currentIndex, animated: false)
            collectionView.layoutIfNeeded()
            hasPositionedInitialPage = true
        }
    }

    func update(images: [GeneratedImage], selectedIndex: Int) {
        let newEntries = images.map { (id: GeneratedImageStableID(image: $0), image: $0) }
        let oldIDs = entries.map(\.id)
        let newIDs = newEntries.map(\.id)
        let clampedIndex = newEntries.isEmpty ? 0 : min(max(selectedIndex, 0), newEntries.count - 1)
        collectionView.isScrollEnabled = newEntries.count > 1

        if oldIDs == newIDs {
            entries = newEntries
            if clampedIndex != currentIndex {
                currentIndex = clampedIndex
                if hasPositionedInitialPage {
                    alignContentOffset(to: currentIndex, animated: false)
                }
                reportCurrentCellZoomState()
                prefetchNeighbors(around: currentIndex)
            }
            return
        }

        // 支持纯删除子序列时走局部 performBatchUpdates，保持剩余页缩放与流畅退场
        if window != nil,
            bounds.width > 0,
            !oldIDs.isEmpty,
            collectionView.numberOfItems(inSection: 0) == oldIDs.count,
            let deletedOffsets = Self.deletedIndices(from: oldIDs, to: newIDs)
        {
            currentIndex = clampedIndex
            let indexPaths = deletedOffsets.map { IndexPath(item: $0, section: 0) }
            collectionView.performBatchUpdates {
                self.entries = newEntries
                collectionView.deleteItems(at: indexPaths)
            } completion: { [weak self] _ in
                guard let self else { return }
                self.alignContentOffset(to: self.currentIndex, animated: false)
                self.reportCurrentCellZoomState()
                self.prefetchNeighbors(around: self.currentIndex)
            }
            return
        }

        entries = newEntries
        currentIndex = clampedIndex
        collectionView.reloadData()
        if bounds.width > 0, bounds.height > 0 {
            collectionView.layoutIfNeeded()
            alignContentOffset(to: currentIndex, animated: false)
            hasPositionedInitialPage = true
        }
        reportCurrentCellZoomState()
        prefetchNeighbors(around: currentIndex)
    }

    func currentImageFrame(in targetView: UIView) -> CGRect? {
        guard entries.indices.contains(currentIndex),
            let cell = collectionView.cellForItem(
                at: IndexPath(item: currentIndex, section: 0)
            ) as? GeneratedImagePageCell
        else {
            return nil
        }
        return cell.currentImageFrame(in: targetView)
    }

    // MARK: - UICollectionViewDataSource

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        entries.count
    }

    func collectionView(
        _ collectionView: UICollectionView,
        cellForItemAt indexPath: IndexPath
    ) -> UICollectionViewCell {
        guard
            let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: GeneratedImagePageCell.reuseIdentifier,
                for: indexPath
            ) as? GeneratedImagePageCell
        else {
            return UICollectionViewCell()
        }
        let entry = entries[indexPath.item]
        cell.onSingleTap = { [weak self] in
            self?.onSingleTap()
        }
        cell.onSwipeUp = { [weak self] in
            self?.onSwipeUp()
        }
        let stableID = entry.id
        cell.onZoomStateChanged = { [weak self] isZoomed in
            guard let self else { return }
            if self.entries.indices.contains(self.currentIndex),
                self.entries[self.currentIndex].id == stableID
            {
                self.onZoomStateChanged(isZoomed)
            }
        }
        cell.configure(
            stableID: entry.id,
            imageData: entry.image.data,
            maxPixelSize: maxPixelSize
        )
        return cell
    }

    func collectionView(
        _ collectionView: UICollectionView,
        didEndDisplaying cell: UICollectionViewCell,
        forItemAt indexPath: IndexPath
    ) {
        (cell as? GeneratedImagePageCell)?.resetZoomIfNeeded()
    }

    func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
        collectionView.bounds.size
    }

    // MARK: - UIScrollViewDelegate

    func scrollViewWillEndDragging(
        _ scrollView: UIScrollView,
        withVelocity velocity: CGPoint,
        targetContentOffset: UnsafeMutablePointer<CGPoint>
    ) {
        let pageWidth = collectionView.bounds.width
        guard pageWidth > 0, !entries.isEmpty else { return }
        let targetIndex = min(
            max(Int((targetContentOffset.pointee.x / pageWidth).rounded()), 0),
            entries.count - 1
        )
        prefetchNeighbors(around: targetIndex)
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        syncSettledPageFromScrollOffset()
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        isProgrammaticScroll = false
        syncSettledPageFromScrollOffset()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            syncSettledPageFromScrollOffset()
        }
    }

    // MARK: - Helpers

    private func syncSettledPageFromScrollOffset() {
        guard !isProgrammaticScroll else { return }
        let pageWidth = collectionView.bounds.width
        guard pageWidth > 0, !entries.isEmpty else { return }
        let resolved = min(
            max(Int((collectionView.contentOffset.x / pageWidth).rounded()), 0),
            entries.count - 1
        )
        if resolved != currentIndex {
            currentIndex = resolved
            onSelectIndex(resolved)
        }
        reportCurrentCellZoomState()
        prefetchNeighbors(around: currentIndex)
    }

    private func alignContentOffset(to index: Int, animated: Bool) {
        let pageWidth = collectionView.bounds.width
        guard pageWidth > 0, entries.indices.contains(index) else { return }
        let targetOffset = CGPoint(x: CGFloat(index) * pageWidth, y: 0)
        if abs(collectionView.contentOffset.x - targetOffset.x) > 0.5 {
            isProgrammaticScroll = animated
            collectionView.setContentOffset(targetOffset, animated: animated)
        }
    }

    private func reportCurrentCellZoomState() {
        guard entries.indices.contains(currentIndex),
            let cell = collectionView.cellForItem(
                at: IndexPath(item: currentIndex, section: 0)
            ) as? GeneratedImagePageCell
        else {
            onZoomStateChanged(false)
            return
        }
        onZoomStateChanged(cell.isZoomed)
    }

    private func prefetchNeighbors(around index: Int) {
        guard entries.count > 1 else { return }
        var requests: [ImageRequest] = []
        for offset in [-1, 1] {
            let neighbor = index + offset
            guard entries.indices.contains(neighbor) else { continue }
            requests.append(
                DataImageView.makeRequest(
                    data: entries[neighbor].image.data,
                    maxPixelSize: maxPixelSize
                )
            )
        }
        if !requests.isEmpty {
            prefetcher.startPrefetching(with: requests)
        }
    }

    static func deletedIndices(
        from oldIDs: [GeneratedImageStableID],
        to newIDs: [GeneratedImageStableID]
    ) -> [Int]? {
        guard !newIDs.isEmpty, newIDs.count < oldIDs.count else { return nil }
        var deleted: [Int] = []
        var newCursor = 0
        for (oldIndex, oldID) in oldIDs.enumerated() {
            if newCursor < newIDs.count && oldID == newIDs[newCursor] {
                newCursor += 1
            } else {
                deleted.append(oldIndex)
            }
        }
        return newCursor == newIDs.count ? deleted : nil
    }
}

private final class GeneratedImagePageCell: UICollectionViewCell {
    static let reuseIdentifier = "GeneratedImagePageCell"

    private let scrollContainer = ZoomableScrollContainerView()
    private var loadedID: GeneratedImageStableID?
    private var imageTask: ImageTask?
    private var loadTask: Task<Void, Never>?

    var onSingleTap: (() -> Void)? {
        get { scrollContainer.onSingleTap }
        set { scrollContainer.onSingleTap = newValue }
    }

    var onSwipeUp: (() -> Void)? {
        get { scrollContainer.onSwipeUp }
        set { scrollContainer.onSwipeUp = newValue }
    }

    var onZoomStateChanged: ((Bool) -> Void)? {
        get { scrollContainer.onZoomStateChanged }
        set { scrollContainer.onZoomStateChanged = newValue }
    }

    var isZoomed: Bool {
        scrollContainer.isZoomed
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .clear
        scrollContainer.frame = contentView.bounds.insetBy(dx: GalleryViewerPageCell.horizontalContentInset, dy: 0)
        contentView.addSubview(scrollContainer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    deinit {
        imageTask?.cancel()
        loadTask?.cancel()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let targetFrame = contentView.bounds.insetBy(dx: GalleryViewerPageCell.horizontalContentInset, dy: 0)
        if scrollContainer.frame != targetFrame {
            scrollContainer.frame = targetFrame
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        cancelLoad()
        loadedID = nil
        scrollContainer.onSingleTap = nil
        scrollContainer.onSwipeUp = nil
        scrollContainer.onZoomStateChanged = nil
        scrollContainer.setImage(nil, resetZoom: true)
    }

    func configure(stableID: GeneratedImageStableID, imageData: Data, maxPixelSize: Int) {
        if loadedID == stableID && scrollContainer.imageView.image != nil {
            return
        }
        cancelLoad()
        loadedID = stableID

        guard !imageData.isEmpty else {
            scrollContainer.setImage(nil, resetZoom: true)
            return
        }

        let request = DataImageView.makeRequest(data: imageData, maxPixelSize: maxPixelSize)
        if let cached = GalleryImagePipeline.shared.cache[request] {
            scrollContainer.setImage(cached.image, resetZoom: true)
            return
        }

        scrollContainer.setImage(nil, resetZoom: true)
        let task = GalleryImagePipeline.shared.imageTask(with: request)
        imageTask = task
        loadTask = Task { [weak self] in
            do {
                let image = try await task.image
                guard !Task.isCancelled, let self, self.loadedID == stableID else { return }
                self.scrollContainer.setImage(image, resetZoom: true)
            } catch {
                // 已取消或解码失败
            }
        }
    }

    func resetZoomIfNeeded() {
        scrollContainer.resetZoom(animated: false)
    }

    func currentImageFrame(in targetView: UIView) -> CGRect? {
        let imageView = scrollContainer.imageView
        guard imageView.window != nil,
            targetView.window != nil,
            imageView.image != nil,
            !imageView.bounds.isEmpty
        else {
            return nil
        }
        return imageView.convert(imageView.bounds, to: targetView)
    }

    private func cancelLoad() {
        imageTask?.cancel()
        imageTask = nil
        loadTask?.cancel()
        loadTask = nil
    }
}
