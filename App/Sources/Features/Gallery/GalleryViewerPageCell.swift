import NovelCore
import Nuke
import UIKit

/// 原生横向分页大图预览单页 Cell：
/// 内嵌 `ZoomableScrollContainerView`，在同一 `UIImageView` 内实现「第 0 帧高清命中直出，未命中时清晰缩略图兜底并即解即显」，
/// 手工 frame 布局免除首次创建 Cell 时的 AutoLayout 约束求解。
final class GalleryViewerPageCell: UICollectionViewCell {
    static let reuseIdentifier = "GalleryViewerPageCell"
    static let interPageSpacing: CGFloat = 16
    static let horizontalContentInset: CGFloat = interPageSpacing * 0.5

    private let scrollContainer = ZoomableScrollContainerView()

    private var loadedFileName: String?
    private var isShowingFullImage = false
    private var fullImageTask: ImageTask?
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

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .clear
        scrollContainer.frame = contentView.bounds.insetBy(dx: Self.horizontalContentInset, dy: 0)
        contentView.addSubview(scrollContainer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let targetFrame = contentView.bounds.insetBy(dx: Self.horizontalContentInset, dy: 0)
        if scrollContainer.frame != targetFrame {
            scrollContainer.frame = targetFrame
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        cancelLoad()
        loadedFileName = nil
        isShowingFullImage = false
        scrollContainer.onSingleTap = nil
        scrollContainer.onSwipeUp = nil
        scrollContainer.onZoomStateChanged = nil
        scrollContainer.setImage(nil, resetZoom: true)
    }

    func configure(item: GalleryItem, imageFiles: any GalleryImageFileStore) {
        if loadedFileName == item.fileName && isShowingFullImage && scrollContainer.imageView.image != nil {
            return
        }

        cancelLoad()
        loadedFileName = item.fileName
        isShowingFullImage = false

        var fullRequest = GalleryImagePipeline.fullImageRequest(
            fileName: item.fileName,
            imageFiles: imageFiles
        )
        fullRequest.priority = .veryHigh
        if let cachedFull = GalleryImagePipeline.shared.cache[fullRequest] {
            isShowingFullImage = true
            scrollContainer.setImage(cachedFull.image, resetZoom: true)
            return
        }

        if let cachedThumb = GalleryImagePipeline.cachedBestThumbnail(
            for: item.fileName,
            imageFiles: imageFiles
        ) {
            scrollContainer.setImage(cachedThumb, resetZoom: true)
        } else {
            scrollContainer.setImage(nil, resetZoom: true)
        }

        let expectedFileName = item.fileName
        let task = GalleryImagePipeline.shared.imageTask(with: fullRequest)
        fullImageTask = task
        loadTask = Task { [weak self] in
            do {
                let fullImage = try await task.image
                guard !Task.isCancelled, let self, self.loadedFileName == expectedFileName else {
                    return
                }
                self.applyFullImage(fullImage)
            } catch {
                // 取消或原图读取失败时保留缩略图占位，避免闪烁或覆盖复用后的页面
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

    private func applyFullImage(_ image: UIImage) {
        isShowingFullImage = true
        scrollContainer.replaceImagePreservingZoom(image)
    }

    private func cancelLoad() {
        fullImageTask?.cancel()
        fullImageTask = nil
        loadTask?.cancel()
        loadTask = nil
    }
}
