import NovelCore
import Nuke
import UIKit

/// 原生 UIKit 图库网格 Cell：
/// 对标 iOS 26 原生照片应用采用全出血 1:1 方格与克制角标；
/// 同步命中 Nuke 内存缓存零空白帧，`reconfigureItems` 原地刷新收藏/标签/选中态不重载图像，
/// 并保持与 VoiceOver 及 Maestro UI 测试一致的无障碍语义。
final class GalleryCollectionViewCell: UICollectionViewCell {
    static let reuseIdentifier = "GalleryCollectionViewCell"

    /// 供 iOS 26 原生 Zoom 转场使用的纯净画面视图，避免收藏/标签角标在缩放过程中一起拉伸变形。
    var zoomTransitionSourceView: UIView {
        imageView
    }

    private let imageView: UIImageView = {
        let view = UIImageView()
        view.contentMode = .scaleAspectFill
        view.clipsToBounds = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let placeholderImageView: UIImageView = {
        let config = UIImage.SymbolConfiguration(textStyle: .title3)
        let view = UIImageView(image: UIImage(systemName: AppSymbols.photo, withConfiguration: config))
        view.tintColor = .tertiaryLabel
        view.contentMode = .scaleAspectFit
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let selectionOverlayView: UIView = {
        let view = UIView()
        view.backgroundColor = UIColor.white.withAlphaComponent(0.22)
        view.isUserInteractionEnabled = false
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let favoriteIconView: UIImageView = {
        let config = UIImage.SymbolConfiguration(textStyle: .caption1).applying(
            UIImage.SymbolConfiguration(weight: .semibold)
        )
        let view = UIImageView(image: UIImage(systemName: AppSymbols.favoriteFilled, withConfiguration: config))
        view.tintColor = .white
        view.contentMode = .scaleAspectFit
        view.layer.shadowColor = UIColor.black.cgColor
        view.layer.shadowOpacity = 0.55
        view.layer.shadowRadius = 2.5
        view.layer.shadowOffset = CGSize(width: 0, height: 1)
        view.layer.masksToBounds = false
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let compactTagIconView: UIImageView = {
        let config = UIImage.SymbolConfiguration(textStyle: .caption2).applying(
            UIImage.SymbolConfiguration(weight: .semibold)
        )
        let view = UIImageView(image: UIImage(systemName: AppSymbols.tag, withConfiguration: config))
        view.tintColor = UIColor.white.withAlphaComponent(0.92)
        view.contentMode = .scaleAspectFit
        view.layer.shadowColor = UIColor.black.cgColor
        view.layer.shadowOpacity = 0.55
        view.layer.shadowRadius = 2.5
        view.layer.shadowOffset = CGSize(width: 0, height: 1)
        view.layer.masksToBounds = false
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let tagBadgeView: UIView = {
        let view = UIView()
        view.backgroundColor = UIColor.black.withAlphaComponent(0.42)
        view.layer.cornerCurve = .continuous
        view.clipsToBounds = true
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let tagLabel: UILabel = {
        let label = UILabel()
        let basePointSize = UIFontDescriptor.preferredFontDescriptor(
            withTextStyle: .caption2,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)
        ).pointSize
        label.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(
            for: .systemFont(ofSize: basePointSize, weight: .medium)
        )
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .white
        label.lineBreakMode = .byTruncatingTail
        label.numberOfLines = 1
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private let selectionBadgeView: UIView = {
        let view = UIView()
        view.layer.cornerRadius = 11
        view.layer.cornerCurve = .continuous
        view.layer.shadowColor = UIColor.black.cgColor
        view.layer.shadowOpacity = 0.35
        view.layer.shadowRadius = 2
        view.layer.shadowOffset = CGSize(width: 0, height: 1)
        view.layer.shadowPath = UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: 22, height: 22)).cgPath
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let selectionCheckmarkView: UIImageView = {
        let config = UIImage.SymbolConfiguration(textStyle: .caption2).applying(
            UIImage.SymbolConfiguration(weight: .bold)
        )
        let view = UIImageView(image: UIImage(systemName: AppSymbols.copied, withConfiguration: config))
        view.tintColor = .white
        view.contentMode = .scaleAspectFit
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private var loadedFileName: String?
    private var loadedMaxPixelSize: Int = 0
    private var imageTask: ImageTask?
    private var loadTask: Task<Void, Never>?
    private var transparencyTask: Task<Void, Never>?
    private var hasVisibleTags = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupHierarchy()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let cornerRadius: CGFloat = traitCollection.horizontalSizeClass == .regular ? 8 : 0
        if contentView.layer.cornerRadius != cornerRadius {
            contentView.layer.cornerRadius = cornerRadius
            contentView.layer.cornerCurve = .continuous
            contentView.clipsToBounds = cornerRadius > 0
            imageView.layer.cornerRadius = cornerRadius
            imageView.layer.cornerCurve = .continuous
        }
        tagBadgeView.layer.cornerRadius = tagBadgeView.bounds.height * 0.5
        updateTagIndicatorPresentation()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        cancelImageLoad()
        selectionOverlayView.layer.removeAllAnimations()
        favoriteIconView.layer.removeAllAnimations()
        compactTagIconView.layer.removeAllAnimations()
        tagBadgeView.layer.removeAllAnimations()
        selectionBadgeView.layer.removeAllAnimations()
        selectionCheckmarkView.layer.removeAllAnimations()

        loadedFileName = nil
        loadedMaxPixelSize = 0
        hasVisibleTags = false
        imageView.image = nil
        imageView.backgroundColor = .clear
        placeholderImageView.isHidden = false

        selectionOverlayView.alpha = 0
        selectionOverlayView.isHidden = true
        favoriteIconView.alpha = 0
        favoriteIconView.isHidden = true
        compactTagIconView.alpha = 0
        compactTagIconView.isHidden = true
        tagBadgeView.alpha = 0
        tagBadgeView.isHidden = true
        selectionBadgeView.alpha = 0
        selectionBadgeView.transform = .identity
        selectionBadgeView.isHidden = true
        selectionCheckmarkView.alpha = 0
        selectionCheckmarkView.isHidden = true
    }

    func configure(
        item: GalleryItem,
        isSelecting: Bool,
        isSelected: Bool,
        imageFiles: any GalleryImageFileStore,
        thumbnailMaxPixelSize: Int = GalleryImagePipeline.defaultThumbnailMaxPixelSize,
        animated: Bool = false
    ) {
        updatePresentation(item: item, isSelecting: isSelecting, isSelected: isSelected, animated: animated)

        let targetPixelSize = GalleryImagePipeline.normalizedThumbnailPixelSize(for: thumbnailMaxPixelSize)
        let isSameFile = loadedFileName == item.fileName && imageView.image != nil
        if isSameFile && loadedMaxPixelSize >= targetPixelSize {
            return
        }

        cancelImageLoad()
        loadedFileName = item.fileName
        loadedMaxPixelSize = targetPixelSize

        let request = GalleryImagePipeline.thumbnailRequest(
            fileName: item.fileName,
            imageFiles: imageFiles,
            maxPixelSize: targetPixelSize
        )
        if let cached = GalleryImagePipeline.shared.cache[request] {
            applyRenderedImage(cached.image, fileName: item.fileName)
            return
        }

        if !isSameFile {
            imageView.image = nil
            imageView.backgroundColor = .clear
            placeholderImageView.isHidden = false
        }

        let expectedFileName = item.fileName
        let task = GalleryImagePipeline.shared.imageTask(with: request)
        imageTask = task
        loadTask = Task { [weak self] in
            do {
                let image = try await task.image
                guard !Task.isCancelled, let self, self.loadedFileName == expectedFileName else {
                    return
                }
                self.applyRenderedImage(image, fileName: expectedFileName)
            } catch {
                // 任务取消或文件丢失时保留占位图，不覆盖后续复用内容
            }
        }
    }

    private func applyRenderedImage(_ image: UIImage, fileName: String) {
        imageView.image = image
        placeholderImageView.isHidden = true
        transparencyTask?.cancel()
        transparencyTask = nil

        guard let cgImage = image.cgImage else {
            imageView.backgroundColor = .clear
            return
        }
        switch cgImage.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            imageView.backgroundColor = .clear
            return
        default:
            break
        }

        let cacheKey = "gallery-thumb-\(fileName)"
        if let cached = ImageTransparencyDetector.cachedTransparency(for: cacheKey) {
            imageView.backgroundColor = cached ? TransparencyCheckerboardPattern.adaptiveColor : .clear
            return
        }

        imageView.backgroundColor = .clear
        transparencyTask = Task { @MainActor [weak self] in
            let hasAlpha = await ImageTransparencyDetector.detectMeaningfulTransparency(
                in: cgImage,
                cacheKey: cacheKey
            )
            guard !Task.isCancelled, let self, self.loadedFileName == fileName else { return }
            self.imageView.backgroundColor = hasAlpha ? TransparencyCheckerboardPattern.adaptiveColor : .clear
        }
    }

    private func setupHierarchy() {
        contentView.backgroundColor = .secondarySystemBackground
        contentView.layer.cornerRadius = 0
        contentView.clipsToBounds = true

        contentView.addSubview(imageView)
        contentView.addSubview(placeholderImageView)
        contentView.addSubview(selectionOverlayView)
        contentView.addSubview(favoriteIconView)
        contentView.addSubview(compactTagIconView)
        contentView.addSubview(tagBadgeView)
        tagBadgeView.addSubview(tagLabel)
        contentView.addSubview(selectionBadgeView)
        selectionBadgeView.addSubview(selectionCheckmarkView)

        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: contentView.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            placeholderImageView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            placeholderImageView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),

            selectionOverlayView.topAnchor.constraint(equalTo: contentView.topAnchor),
            selectionOverlayView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            selectionOverlayView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            selectionOverlayView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            favoriteIconView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -6),
            favoriteIconView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6),

            compactTagIconView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 6),
            compactTagIconView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6),

            tagBadgeView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 5),
            tagBadgeView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -5),
            tagBadgeView.trailingAnchor.constraint(
                lessThanOrEqualTo: contentView.trailingAnchor,
                constant: -26
            ),

            tagLabel.topAnchor.constraint(equalTo: tagBadgeView.topAnchor, constant: 2),
            tagLabel.bottomAnchor.constraint(equalTo: tagBadgeView.bottomAnchor, constant: -2),
            tagLabel.leadingAnchor.constraint(equalTo: tagBadgeView.leadingAnchor, constant: 6),
            tagLabel.trailingAnchor.constraint(equalTo: tagBadgeView.trailingAnchor, constant: -6),

            selectionBadgeView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -6),
            selectionBadgeView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6),
            selectionBadgeView.widthAnchor.constraint(equalToConstant: 22),
            selectionBadgeView.heightAnchor.constraint(equalToConstant: 22),

            selectionCheckmarkView.centerXAnchor.constraint(equalTo: selectionBadgeView.centerXAnchor),
            selectionCheckmarkView.centerYAnchor.constraint(equalTo: selectionBadgeView.centerYAnchor),
            selectionCheckmarkView.widthAnchor.constraint(equalToConstant: 11),
            selectionCheckmarkView.heightAnchor.constraint(equalToConstant: 11),
        ])
    }

    func updatePresentation(item: GalleryItem, isSelecting: Bool, isSelected: Bool, animated: Bool) {
        updateBadges(item: item, isSelecting: isSelecting, isSelected: isSelected, animated: animated)
        updateAccessibility(for: item)
    }

    private func updateBadges(item: GalleryItem, isSelecting: Bool, isSelected: Bool, animated: Bool) {
        let showFavorite = !isSelecting && item.isFavorite
        if !isSelecting, let firstTag = item.customTags.first {
            if item.customTags.count > 1 {
                let extra = (item.customTags.count - 1).formatted()
                tagLabel.text = "#\(firstTag) +\(extra)"
            } else {
                tagLabel.text = "#\(firstTag)"
            }
            hasVisibleTags = true
        } else {
            hasVisibleTags = false
        }

        let showSelectionOverlay = isSelecting && isSelected
        let showSelectionBadge = isSelecting
        let showCheckmark = isSelecting && isSelected
        let isCompactTile = bounds.width > 0 && bounds.width < 104
        let showTagBadge = hasVisibleTags && !isCompactTile
        let showCompactTagIcon = hasVisibleTags && isCompactTile

        let accentColor = UIColor(named: "AccentColor") ?? tintColor
        let targetBadgeBackground =
            isSelected ? accentColor : UIColor.black.withAlphaComponent(0.22)
        let targetBadgeBorderColor =
            isSelected ? UIColor.white.cgColor : UIColor.white.withAlphaComponent(0.92).cgColor

        let applyFinalStates = {
            self.favoriteIconView.alpha = showFavorite ? 1 : 0
            self.tagBadgeView.alpha = showTagBadge ? 1 : 0
            self.compactTagIconView.alpha = showCompactTagIcon ? 1 : 0
            self.selectionOverlayView.alpha = showSelectionOverlay ? 1 : 0
            self.selectionBadgeView.alpha = showSelectionBadge ? 1 : 0
            self.selectionBadgeView.transform = .identity
            if showSelectionBadge {
                self.selectionBadgeView.backgroundColor = targetBadgeBackground
                self.selectionBadgeView.layer.borderWidth = 1.5
                self.selectionBadgeView.layer.borderColor = targetBadgeBorderColor
            }
            self.selectionCheckmarkView.alpha = showCheckmark ? 1 : 0
        }

        let syncHiddenStates = {
            self.favoriteIconView.isHidden = !showFavorite
            self.tagBadgeView.isHidden = !showTagBadge
            self.compactTagIconView.isHidden = !showCompactTagIcon
            self.selectionOverlayView.isHidden = !showSelectionOverlay
            self.selectionBadgeView.isHidden = !showSelectionBadge
            self.selectionCheckmarkView.isHidden = !showCheckmark
        }

        guard animated else {
            applyFinalStates()
            syncHiddenStates()
            return
        }

        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        if showFavorite && favoriteIconView.isHidden {
            favoriteIconView.alpha = 0
            favoriteIconView.isHidden = false
        }
        if showTagBadge && tagBadgeView.isHidden {
            tagBadgeView.alpha = 0
            tagBadgeView.isHidden = false
        }
        if showCompactTagIcon && compactTagIconView.isHidden {
            compactTagIconView.alpha = 0
            compactTagIconView.isHidden = false
        }
        if showSelectionOverlay && selectionOverlayView.isHidden {
            selectionOverlayView.alpha = 0
            selectionOverlayView.isHidden = false
        }
        if showSelectionBadge && selectionBadgeView.isHidden {
            selectionBadgeView.alpha = 0
            selectionBadgeView.backgroundColor = targetBadgeBackground
            selectionBadgeView.layer.borderWidth = 1.5
            selectionBadgeView.layer.borderColor = targetBadgeBorderColor
            selectionBadgeView.transform =
                reduceMotion ? .identity : CGAffineTransform(scaleX: 0.82, y: 0.82)
            selectionBadgeView.isHidden = false
        }
        if showCheckmark && selectionCheckmarkView.isHidden {
            selectionCheckmarkView.alpha = 0
            selectionCheckmarkView.isHidden = false
        }

        UIView.animate(
            withDuration: reduceMotion ? 0.15 : 0.22,
            delay: 0,
            options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]
        ) {
            applyFinalStates()
        } completion: { finished in
            guard finished else { return }
            syncHiddenStates()
        }
    }

    private func updateTagIndicatorPresentation() {
        guard hasVisibleTags else {
            tagBadgeView.alpha = 0
            tagBadgeView.isHidden = true
            compactTagIconView.alpha = 0
            compactTagIconView.isHidden = true
            return
        }
        // 高密度五列月视图下单元格较窄，降级为轻量白色标签角标避免文字截断拥挤
        let isCompactTile = bounds.width > 0 && bounds.width < 104
        tagBadgeView.isHidden = isCompactTile
        tagBadgeView.alpha = isCompactTile ? 0 : 1
        compactTagIconView.isHidden = !isCompactTile
        compactTagIconView.alpha = isCompactTile ? 1 : 0
    }

    private func updateAccessibility(for item: GalleryItem) {
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel =
            item.prompt.isEmpty
            ? String(localized: "作品预览")
            : String(localized: "作品，\(item.prompt)")
    }

    private func cancelImageLoad() {
        imageTask?.cancel()
        imageTask = nil
        loadTask?.cancel()
        loadTask = nil
        transparencyTask?.cancel()
        transparencyTask = nil
    }
}
