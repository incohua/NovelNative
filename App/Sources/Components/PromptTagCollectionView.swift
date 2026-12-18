import NovelCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// UIKit 左对齐流式布局（带按容器宽度缓存的 O(1) 帧属性字典）：专为 100+ 提示词标签芯片设计，支持原生 Drag/Drop 占位让位。
final class PromptTagLeftAlignedFlowLayout: UICollectionViewFlowLayout {
    private var cachedAttributes: [UICollectionViewLayoutAttributes] = []
    private var cachedAttributesByIndexPath: [IndexPath: UICollectionViewLayoutAttributes] = [:]
    private var cachedContentSize: CGSize = .zero
    private var cachedLayoutWidth: CGFloat = -1

    override init() {
        super.init()
        minimumInteritemSpacing = 8
        minimumLineSpacing = 8
        sectionInset = .zero
        scrollDirection = .vertical
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    override func invalidateLayout(with context: UICollectionViewLayoutInvalidationContext) {
        super.invalidateLayout(with: context)
        cachedAttributes.removeAll(keepingCapacity: true)
        cachedAttributesByIndexPath.removeAll(keepingCapacity: true)
        cachedContentSize = .zero
        cachedLayoutWidth = -1
    }

    override func prepare() {
        super.prepare()
        guard let collectionView else { return }

        let availableWidth = max(
            0,
            collectionView.bounds.width
                - collectionView.contentInset.left
                - collectionView.contentInset.right
        )
        if !cachedAttributes.isEmpty, abs(cachedLayoutWidth - availableWidth) <= 0.5 {
            return
        }

        cachedAttributes.removeAll(keepingCapacity: true)
        cachedAttributesByIndexPath.removeAll(keepingCapacity: true)

        let sectionCount = collectionView.numberOfSections
        guard sectionCount > 0 else {
            cachedContentSize = CGSize(width: availableWidth, height: 0)
            cachedLayoutWidth = availableWidth
            return
        }

        let flowDelegate = collectionView.delegate as? UICollectionViewDelegateFlowLayout
        let maxContentX = max(sectionInset.left, availableWidth - sectionInset.right)
        var currentY = sectionInset.top
        var hasAnyCell = false

        for section in 0..<sectionCount {
            let itemCount = collectionView.numberOfItems(inSection: section)
            guard itemCount > 0 else { continue }
            hasAnyCell = true

            var currentX = sectionInset.left
            var currentRowHeight: CGFloat = 0

            for item in 0..<itemCount {
                let indexPath = IndexPath(item: item, section: section)
                let size =
                    flowDelegate?.collectionView?(
                        collectionView,
                        layout: self,
                        sizeForItemAt: indexPath
                    ) ?? itemSize

                if currentX > sectionInset.left && currentX + size.width > maxContentX + 0.5 {
                    currentX = sectionInset.left
                    currentY += currentRowHeight + minimumLineSpacing
                    currentRowHeight = 0
                }

                let attributes = UICollectionViewLayoutAttributes(forCellWith: indexPath)
                attributes.frame = CGRect(x: currentX, y: currentY, width: size.width, height: size.height)
                cachedAttributes.append(attributes)
                cachedAttributesByIndexPath[indexPath] = attributes

                currentX += size.width + minimumInteritemSpacing
                currentRowHeight = max(currentRowHeight, size.height)
            }

            currentY += currentRowHeight
            if section + 1 < sectionCount {
                currentY += minimumLineSpacing
            }
        }

        let totalHeight = hasAnyCell ? (currentY + sectionInset.bottom) : 0
        cachedContentSize = CGSize(width: availableWidth, height: totalHeight)
        cachedLayoutWidth = availableWidth
    }

    override var collectionViewContentSize: CGSize {
        cachedContentSize
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        cachedAttributes.compactMap { attr in
            guard attr.frame.intersects(rect) else { return nil }
            return attr.copy() as? UICollectionViewLayoutAttributes
        }
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        if let cached = cachedAttributesByIndexPath[indexPath]?.copy() as? UICollectionViewLayoutAttributes {
            return cached
        }
        return super.layoutAttributesForItem(at: indexPath)
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        guard let collectionView else { return false }
        return abs(collectionView.bounds.width - newBounds.width) > 0.5
    }
}

/// 提示词标签芯片配置快照（纯值类型，用于零开销 Cell 增量刷新与尺寸估算）。
nonisolated struct PromptTagChipRenderItem: Equatable, Sendable {
    let identified: IdentifiedPromptTag
    let translation: String?
    let badge: String?
    let accessibilityLabel: String

    var id: IdentifiedPromptTag.ID { identified.id }
    var token: PromptTagToken { identified.token }
    var index: Int { identified.index }
}

/// 纯 UIKit 双语提示词标签芯片 Cell（零 SwiftUI 嵌套 Hosting，120fps 滑动与 100+ 拖拽复用）。
final class PromptTagChipCell: UICollectionViewCell {
    static let reuseIdentifier = "PromptTagChipCell"

    private let pillBackgroundView = UIView()
    private let dashedBorderLayer = CAShapeLayer()
    private let stackView = UIStackView()
    private let disabledIconView = UIImageView()
    private let primaryLabel = UILabel()
    private let translationLabel = UILabel()
    private let badgeLabel = UILabel()

    private var showsDashedBorder = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupHierarchy()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupHierarchy()
    }

    private func setupHierarchy() {
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        pillBackgroundView.translatesAutoresizingMaskIntoConstraints = false
        pillBackgroundView.layer.cornerCurve = .continuous
        pillBackgroundView.clipsToBounds = true
        contentView.addSubview(pillBackgroundView)

        dashedBorderLayer.fillColor = UIColor.clear.cgColor
        dashedBorderLayer.lineWidth = 1
        dashedBorderLayer.lineDashPattern = [4, 3]
        dashedBorderLayer.isHidden = true
        pillBackgroundView.layer.addSublayer(dashedBorderLayer)

        stackView.axis = .horizontal
        stackView.alignment = .center
        stackView.spacing = 5
        stackView.translatesAutoresizingMaskIntoConstraints = false
        pillBackgroundView.addSubview(stackView)

        let iconConfig = UIImage.SymbolConfiguration(textStyle: .caption2, scale: .small)
        disabledIconView.image = UIImage(systemName: AppSymbols.eyeSlash, withConfiguration: iconConfig)
        disabledIconView.tintColor = .tertiaryLabel
        disabledIconView.setContentHuggingPriority(.required, for: .horizontal)
        disabledIconView.setContentCompressionResistancePriority(.required, for: .horizontal)

        primaryLabel.numberOfLines = 2
        primaryLabel.lineBreakMode = .byTruncatingTail
        primaryLabel.adjustsFontForContentSizeCategory = true
        primaryLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        translationLabel.numberOfLines = 1
        translationLabel.lineBreakMode = .byTruncatingTail
        translationLabel.adjustsFontForContentSizeCategory = true
        translationLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        badgeLabel.numberOfLines = 1
        badgeLabel.adjustsFontForContentSizeCategory = true
        badgeLabel.setContentHuggingPriority(.required, for: .horizontal)
        badgeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        stackView.addArrangedSubview(disabledIconView)
        stackView.addArrangedSubview(primaryLabel)
        stackView.addArrangedSubview(translationLabel)
        stackView.addArrangedSubview(badgeLabel)

        NSLayoutConstraint.activate([
            pillBackgroundView.topAnchor.constraint(equalTo: contentView.topAnchor),
            pillBackgroundView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            pillBackgroundView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            pillBackgroundView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),

            stackView.topAnchor.constraint(equalTo: pillBackgroundView.topAnchor, constant: 7),
            stackView.bottomAnchor.constraint(equalTo: pillBackgroundView.bottomAnchor, constant: -7),
            stackView.leadingAnchor.constraint(equalTo: pillBackgroundView.leadingAnchor, constant: 12),
            stackView.trailingAnchor.constraint(equalTo: pillBackgroundView.trailingAnchor, constant: -12),
        ])

        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let radius = pillBackgroundView.bounds.height / 2
        pillBackgroundView.layer.cornerRadius = radius
        if showsDashedBorder {
            let insetRect = pillBackgroundView.bounds.insetBy(dx: 0.5, dy: 0.5)
            dashedBorderLayer.frame = pillBackgroundView.bounds
            dashedBorderLayer.path = UIBezierPath(roundedRect: insetRect, cornerRadius: radius).cgPath
            dashedBorderLayer.strokeColor = UIColor.separator.cgColor
        }
    }

    override var isHighlighted: Bool {
        didSet {
            let reduceMotion = UIAccessibility.isReduceMotionEnabled
            let targetTransform: CGAffineTransform =
                (isHighlighted && !reduceMotion) ? CGAffineTransform(scaleX: 0.94, y: 0.94) : .identity
            let targetAlpha: CGFloat = isHighlighted ? 0.82 : 1.0
            UIView.animate(
                withDuration: reduceMotion ? 0.12 : 0.16,
                delay: 0,
                options: [.beginFromCurrentState, .allowUserInteraction]
            ) {
                self.pillBackgroundView.transform = targetTransform
                self.pillBackgroundView.alpha = targetAlpha
            }
        }
    }

    func configure(with item: PromptTagChipRenderItem, accentColor: UIColor) {
        let token = item.token
        let isDisabled = token.isDisabled

        disabledIconView.isHidden = !isDisabled

        let primaryFont = UIFont.preferredFont(forTextStyle: .subheadline)
        let primaryColor: UIColor = isDisabled ? .secondaryLabel : .label
        if isDisabled {
            primaryLabel.attributedText = NSAttributedString(
                string: token.text,
                attributes: [
                    .font: primaryFont,
                    .foregroundColor: primaryColor,
                    .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                    .strikethroughColor: UIColor.tertiaryLabel,
                ]
            )
        } else {
            primaryLabel.attributedText = nil
            primaryLabel.font = primaryFont
            primaryLabel.textColor = primaryColor
            primaryLabel.text = token.text
        }

        if let translation = item.translation, !translation.isEmpty {
            translationLabel.isHidden = false
            let translationFont = UIFont.preferredFont(forTextStyle: .caption1)
            let translationColor: UIColor = isDisabled ? .tertiaryLabel : .secondaryLabel
            if isDisabled {
                translationLabel.attributedText = NSAttributedString(
                    string: translation,
                    attributes: [
                        .font: translationFont,
                        .foregroundColor: translationColor,
                        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                        .strikethroughColor: UIColor.tertiaryLabel,
                    ]
                )
            } else {
                translationLabel.attributedText = nil
                translationLabel.font = translationFont
                translationLabel.textColor = translationColor
                translationLabel.text = translation
            }
        } else {
            translationLabel.isHidden = true
            translationLabel.attributedText = nil
            translationLabel.text = nil
        }

        if let badge = item.badge {
            badgeLabel.isHidden = false
            let caption2 = UIFont.preferredFont(forTextStyle: .caption2)
            badgeLabel.font = UIFont.monospacedDigitSystemFont(ofSize: caption2.pointSize, weight: .bold)
            badgeLabel.textColor =
                isDisabled ? .tertiaryLabel : Self.badgeColor(for: token.emphasis, accent: accentColor)
            badgeLabel.text = badge
        } else {
            badgeLabel.isHidden = true
            badgeLabel.text = nil
        }

        pillBackgroundView.backgroundColor =
            isDisabled ? .quaternarySystemFill : Self.fillColor(for: token.emphasis, accent: accentColor)
        showsDashedBorder = isDisabled
        dashedBorderLayer.isHidden = !isDisabled
        if isDisabled {
            dashedBorderLayer.strokeColor = UIColor.separator.cgColor
        }
        accessibilityLabel = item.accessibilityLabel
        setNeedsLayout()
    }

    static func measureSize(for item: PromptTagChipRenderItem, maxWidth: CGFloat) -> CGSize {
        let horizontalPadding: CGFloat = 24
        let verticalPadding: CGFloat = 14
        let spacing: CGFloat = 5
        let clampedMaxWidth = max(64, maxWidth)

        let primaryFont = UIFont.preferredFont(forTextStyle: .subheadline)
        let translationFont = UIFont.preferredFont(forTextStyle: .caption1)
        let caption2 = UIFont.preferredFont(forTextStyle: .caption2)
        let badgeFont = UIFont.monospacedDigitSystemFont(ofSize: caption2.pointSize, weight: .bold)

        var fixedWidth: CGFloat = horizontalPadding
        var componentCount = 1  // primary

        if item.token.isDisabled {
            fixedWidth += 14
            componentCount += 1
        }
        var badgeSize = CGSize.zero
        if let badge = item.badge {
            badgeSize = (badge as NSString).size(withAttributes: [.font: badgeFont])
            fixedWidth += ceil(badgeSize.width)
            componentCount += 1
        }
        var translationSize = CGSize.zero
        if let translation = item.translation, !translation.isEmpty {
            translationSize = (translation as NSString).size(withAttributes: [.font: translationFont])
            componentCount += 1
        }
        fixedWidth += spacing * CGFloat(max(0, componentCount - 1))

        let singleLinePrimary = (item.token.text as NSString).size(withAttributes: [.font: primaryFont])
        let desiredTotalWidth = fixedWidth + ceil(singleLinePrimary.width) + ceil(translationSize.width)

        if desiredTotalWidth <= clampedMaxWidth {
            let contentHeight = max(singleLinePrimary.height, max(translationSize.height, badgeSize.height))
            return CGSize(
                width: ceil(desiredTotalWidth),
                height: max(32, ceil(contentHeight + verticalPadding))
            )
        }

        // 超长标签回落为受控双行测量（预留固定组件与适量译文宽度）
        let reservedForTranslation =
            translationSize.width > 0 ? min(ceil(translationSize.width), clampedMaxWidth * 0.3) : 0
        let primaryAvailable = max(44, clampedMaxWidth - fixedWidth - reservedForTranslation)
        let maxPrimaryHeight = ceil(primaryFont.lineHeight * 2 + 1)
        let bounding = (item.token.text as NSString).boundingRect(
            with: CGSize(width: primaryAvailable, height: maxPrimaryHeight),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: primaryFont],
            context: nil
        )
        let clampedPrimaryHeight = min(ceil(bounding.height), maxPrimaryHeight)
        let contentHeight = max(clampedPrimaryHeight, max(translationSize.height, badgeSize.height))
        return CGSize(
            width: floor(clampedMaxWidth),
            height: max(32, ceil(contentHeight + verticalPadding))
        )
    }

    private static func fillColor(for emphasis: PromptEmphasis, accent: UIColor) -> UIColor {
        switch emphasis {
        case .numeric(let weight):
            if weight < 0 {
                return UIColor.systemRed.withAlphaComponent(0.14)
            }
            if weight > 1.0 {
                return accent.withAlphaComponent(0.16)
            }
            return .tertiarySystemFill
        case .brackets(let layers):
            if layers > 0 {
                return accent.withAlphaComponent(0.16)
            }
            return .tertiarySystemFill
        case .none:
            return .tertiarySystemFill
        }
    }

    private static func badgeColor(for emphasis: PromptEmphasis, accent: UIColor) -> UIColor {
        switch emphasis {
        case .numeric(let weight):
            if weight < 0 {
                return .systemRed
            }
            return weight > 1.0 ? accent : .secondaryLabel
        case .brackets(let layers):
            return layers > 0 ? accent : .secondaryLabel
        case .none:
            return .secondaryLabel
        }
    }
}

/// 供编辑浮层实时观察当前选中标签变更的轻量状态桥。
@MainActor
@Observable
final class PromptTagPopoverModel {
    var item: PromptTagChipRenderItem
    var weightStyle: PromptWeightStyle

    init(item: PromptTagChipRenderItem, weightStyle: PromptWeightStyle) {
        self.item = item
        self.weightStyle = weightStyle
    }
}

/// 高性能 UIKit 标签流式集合视图容器：
/// - `UICollectionViewDiffableDataSource` 增量 Diff 驱动 100+ 标签零卡顿刷新；
/// - 原生 `UICollectionViewDragDelegate` + `UICollectionViewDropDelegate` 拖拽占位让位与自动滚边；
/// - 点击芯片以 `UIPopoverPresentationController` 定点锚定弹出 `TagEditPopoverView`，消除每芯片独立 `.popover` 树膨胀。
struct PromptTagCollectionView: UIViewRepresentable {
    let items: [PromptTagChipRenderItem]
    let weightStyle: PromptWeightStyle
    let tagCatalog: any TagCatalogQuerying
    let isEmbeddedInForm: Bool
    let contentInsets: UIEdgeInsets
    let onUpdateTag: (Int, String) -> Void
    let onAdjustWeight: (Int, Int) -> Void
    let onResetWeight: (Int) -> Void
    let onToggleDisabled: (Int) -> Void
    let onRemoveTag: (Int) -> Void
    let onMoveTag: (Int, Int) -> Void
    let onPopoverPresentedChange: ((Bool) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> PromptTagContainerCollectionView {
        let layout = PromptTagLeftAlignedFlowLayout()
        let collectionView = PromptTagContainerCollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceVertical = !isEmbeddedInForm
        collectionView.isScrollEnabled = !isEmbeddedInForm
        collectionView.keyboardDismissMode = isEmbeddedInForm ? .none : .interactive
        collectionView.contentInset = contentInsets
        collectionView.scrollIndicatorInsets = contentInsets
        collectionView.dragInteractionEnabled = true
        collectionView.reorderingCadence = .immediate
        collectionView.register(PromptTagChipCell.self, forCellWithReuseIdentifier: PromptTagChipCell.reuseIdentifier)

        let coordinator = context.coordinator
        collectionView.delegate = coordinator
        collectionView.dragDelegate = coordinator
        collectionView.dropDelegate = coordinator
        coordinator.attach(to: collectionView)
        coordinator.applySnapshot(items: items, animated: false)
        return collectionView
    }

    func updateUIView(_ collectionView: PromptTagContainerCollectionView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self

        if collectionView.contentInset != contentInsets {
            collectionView.contentInset = contentInsets
            collectionView.scrollIndicatorInsets = contentInsets
        }
        let desiredScrollable = !isEmbeddedInForm
        if collectionView.isScrollEnabled != desiredScrollable {
            collectionView.isScrollEnabled = desiredScrollable
            collectionView.alwaysBounceVertical = desiredScrollable
            collectionView.keyboardDismissMode = isEmbeddedInForm ? .none : .interactive
        }

        let animated = !UIAccessibility.isReduceMotionEnabled
        coordinator.applySnapshot(items: items, animated: animated)
        coordinator.syncPresentedPopoverIfNeeded()
    }

    static func dismantleUIView(_ collectionView: PromptTagContainerCollectionView, coordinator: Coordinator) {
        coordinator.teardown()
        collectionView.delegate = nil
        collectionView.dragDelegate = nil
        collectionView.dropDelegate = nil
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView collectionView: PromptTagContainerCollectionView,
        context: Context
    ) -> CGSize? {
        guard isEmbeddedInForm else {
            return nil
        }

        let width = proposal.width ?? collectionView.bounds.width
        let effectiveWidth = max(64, width > 0 ? width : 300)
        let innerWidth = max(64, effectiveWidth - contentInsets.left - contentInsets.right)
        let contentHeight = context.coordinator.measuredFlowHeight(for: items, width: innerWidth)
        let totalHeight = max(36, ceil(contentHeight + contentInsets.top + contentInsets.bottom))
        return CGSize(width: effectiveWidth, height: totalHeight)
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject,
        UICollectionViewDelegateFlowLayout,
        UICollectionViewDragDelegate,
        UICollectionViewDropDelegate,
        UIPopoverPresentationControllerDelegate
    {
        var parent: PromptTagCollectionView
        private weak var collectionView: UICollectionView?
        private var dataSource: UICollectionViewDiffableDataSource<Int, IdentifiedPromptTag.ID>?

        private var items: [PromptTagChipRenderItem] = []
        private var itemsByID: [IdentifiedPromptTag.ID: PromptTagChipRenderItem] = [:]
        private var sizeCache: [SizeCacheKey: CGSize] = [:]
        private var cachedWidthBucket: Int = 0
        private var cachedContentSizeCategory: UIContentSizeCategory?

        private var popoverDelayTask: Task<Void, Never>?
        private var activePopoverTagID: IdentifiedPromptTag.ID?
        private var activePopoverModel: PromptTagPopoverModel?
        private weak var presentedPopoverController: UIViewController?

        private let lightImpact = UIImpactFeedbackGenerator(style: .light)
        private let selectionFeedback = UISelectionFeedbackGenerator()

        private struct SizeCacheKey: Hashable {
            let id: IdentifiedPromptTag.ID
            let text: String
            let translation: String?
            let badge: String?
            let isDisabled: Bool
        }

        init(parent: PromptTagCollectionView) {
            self.parent = parent
        }

        func attach(to collectionView: UICollectionView) {
            self.collectionView = collectionView
            self.dataSource = UICollectionViewDiffableDataSource<Int, IdentifiedPromptTag.ID>(
                collectionView: collectionView
            ) { [weak self] collectionView, indexPath, id in
                guard
                    let cell = collectionView.dequeueReusableCell(
                        withReuseIdentifier: PromptTagChipCell.reuseIdentifier,
                        for: indexPath
                    ) as? PromptTagChipCell
                else {
                    return UICollectionViewCell()
                }
                if let self, let item = self.itemsByID[id] {
                    cell.configure(with: item, accentColor: collectionView.tintColor ?? .systemBlue)
                }
                return cell
            }
        }

        func applySnapshot(items newItems: [PromptTagChipRenderItem], animated: Bool) {
            let oldItemsByID = itemsByID
            let idsChanged = items.map(\.id) != newItems.map(\.id)
            var reconfiguredIDs: [IdentifiedPromptTag.ID] = []

            var nextByID: [IdentifiedPromptTag.ID: PromptTagChipRenderItem] = [:]
            nextByID.reserveCapacity(newItems.count)
            for item in newItems {
                nextByID[item.id] = item
                if let old = oldItemsByID[item.id], old != item {
                    reconfiguredIDs.append(item.id)
                }
            }

            let unchanged = !idsChanged && reconfiguredIDs.isEmpty
            items = newItems
            itemsByID = nextByID
            guard !unchanged, let dataSource else { return }

            var snapshot = NSDiffableDataSourceSnapshot<Int, IdentifiedPromptTag.ID>()
            snapshot.appendSections([0])
            snapshot.appendItems(newItems.map(\.id), toSection: 0)
            if !reconfiguredIDs.isEmpty {
                snapshot.reconfigureItems(reconfiguredIDs)
            }
            dataSource.apply(snapshot, animatingDifferences: animated)
            collectionView?.collectionViewLayout.invalidateLayout()
        }

        func measuredFlowHeight(for targetItems: [PromptTagChipRenderItem], width innerWidth: CGFloat) -> CGFloat {
            guard !targetItems.isEmpty else { return 0 }
            let spacing: CGFloat = 8
            var currentX: CGFloat = 0
            var currentY: CGFloat = 0
            var rowHeight: CGFloat = 0

            for item in targetItems {
                let size = cachedSize(for: item, maxWidth: innerWidth)
                if currentX > 0 && currentX + size.width > innerWidth {
                    currentX = 0
                    currentY += rowHeight + spacing
                    rowHeight = 0
                }
                currentX += size.width + spacing
                rowHeight = max(rowHeight, size.height)
            }
            return currentY + rowHeight
        }

        private func cachedSize(for item: PromptTagChipRenderItem, maxWidth: CGFloat) -> CGSize {
            let bucket = Int(maxWidth.rounded())
            let category = collectionView?.traitCollection.preferredContentSizeCategory
            if bucket != cachedWidthBucket || category != cachedContentSizeCategory {
                sizeCache.removeAll(keepingCapacity: true)
                cachedWidthBucket = bucket
                cachedContentSizeCategory = category
            }

            let key = SizeCacheKey(
                id: item.id,
                text: item.token.text,
                translation: item.translation,
                badge: item.badge,
                isDisabled: item.token.isDisabled
            )
            if let hit = sizeCache[key] {
                return hit
            }
            let measured = PromptTagChipCell.measureSize(for: item, maxWidth: maxWidth)
            if sizeCache.count > 512 {
                sizeCache.removeAll(keepingCapacity: true)
            }
            sizeCache[key] = measured
            return measured
        }

        // MARK: - UICollectionViewDelegateFlowLayout

        func collectionView(
            _ collectionView: UICollectionView,
            layout collectionViewLayout: UICollectionViewLayout,
            sizeForItemAt indexPath: IndexPath
        ) -> CGSize {
            guard items.indices.contains(indexPath.item) else {
                return CGSize(width: 64, height: 32)
            }
            let availableWidth = max(
                64,
                collectionView.bounds.width
                    - collectionView.contentInset.left
                    - collectionView.contentInset.right
            )
            return cachedSize(for: items[indexPath.item], maxWidth: availableWidth)
        }

        func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            guard items.indices.contains(indexPath.item) else { return }
            let item = items[indexPath.item]
            popoverDelayTask?.cancel()

            let dismissedKeyboard = UIApplication.shared.sendAction(
                #selector(UIResponder.resignFirstResponder),
                to: nil,
                from: nil,
                for: nil
            )
            if dismissedKeyboard {
                popoverDelayTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(220))
                    guard !Task.isCancelled, let self else { return }
                    self.presentPopover(for: item.id)
                    self.popoverDelayTask = nil
                }
            } else {
                presentPopover(for: item.id)
            }
        }

        // MARK: - UICollectionViewDragDelegate & DropDelegate

        func collectionView(
            _ collectionView: UICollectionView,
            itemsForBeginning session: any UIDragSession,
            at indexPath: IndexPath
        ) -> [UIDragItem] {
            guard items.indices.contains(indexPath.item) else { return [] }
            dismissPopoverIfNeeded(animated: false)
            let item = items[indexPath.item]
            let provider = NSItemProvider(object: item.token.text as NSString)
            let dragItem = UIDragItem(itemProvider: provider)
            dragItem.localObject = item.id
            return [dragItem]
        }

        func collectionView(
            _ collectionView: UICollectionView,
            dragPreviewParametersForItemAt indexPath: IndexPath
        ) -> UIDragPreviewParameters? {
            guard let cell = collectionView.cellForItem(at: indexPath) else { return nil }
            let params = UIDragPreviewParameters()
            params.visiblePath = UIBezierPath(
                roundedRect: cell.bounds,
                cornerRadius: cell.bounds.height / 2
            )
            params.backgroundColor = .clear
            return params
        }

        func collectionView(
            _ collectionView: UICollectionView,
            dropSessionDidUpdate session: any UIDropSession,
            withDestinationIndexPath destinationIndexPath: IndexPath?
        ) -> UICollectionViewDropProposal {
            guard session.localDragSession != nil, collectionView.hasActiveDrag else {
                return UICollectionViewDropProposal(operation: .forbidden)
            }
            return UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
        }

        func collectionView(
            _ collectionView: UICollectionView,
            performDropWith coordinator: any UICollectionViewDropCoordinator
        ) {
            guard let dropItem = coordinator.items.first else { return }

            let resolvedSourceIndexPath: IndexPath?
            if let draggedID = dropItem.dragItem.localObject as? IdentifiedPromptTag.ID,
                let livePath = dataSource?.indexPath(for: draggedID)
            {
                resolvedSourceIndexPath = livePath
            } else {
                resolvedSourceIndexPath = dropItem.sourceIndexPath
            }
            guard let sourceIndexPath = resolvedSourceIndexPath else { return }

            let destinationIndexPath: IndexPath
            if let dest = coordinator.destinationIndexPath {
                destinationIndexPath = dest
            } else {
                destinationIndexPath = IndexPath(item: max(0, items.count - 1), section: 0)
            }

            let fromIndex = sourceIndexPath.item
            let toIndex = min(max(0, destinationIndexPath.item), max(0, items.count - 1))
            guard fromIndex != toIndex, items.indices.contains(fromIndex) else { return }

            // 乐观应用本地重排快照，确保 coordinator.drop 落位动画直接对齐目标格，消除二次跳闪。
            var reordered = items
            let moved = reordered.remove(at: fromIndex)
            reordered.insert(moved, at: toIndex)
            applySnapshot(items: reordered, animated: !UIAccessibility.isReduceMotionEnabled)

            selectionFeedback.selectionChanged()
            coordinator.drop(dropItem.dragItem, toItemAt: IndexPath(item: toIndex, section: 0))
            parent.onMoveTag(fromIndex, toIndex)
        }

        // MARK: - Popover Presentation

        private func presentPopover(for tagID: IdentifiedPromptTag.ID) {
            guard
                let collectionView,
                let item = itemsByID[tagID],
                let indexPath = dataSource?.indexPath(for: tagID),
                let presenter = nearestViewController(from: collectionView)
            else {
                return
            }

            if presentedPopoverController != nil {
                dismissPopoverIfNeeded(animated: false)
            }

            let popoverModel = PromptTagPopoverModel(item: item, weightStyle: parent.weightStyle)
            let rootView = LiveTagEditPopoverContainer(
                popoverModel: popoverModel,
                tagCatalog: parent.tagCatalog,
                onCommitText: { [weak self] updatedText in
                    guard let self, let current = self.currentItemForPopover() else { return }
                    self.dismissPopoverIfNeeded(animated: true)
                    self.parent.onUpdateTag(current.index, updatedText)
                },
                onAdjustWeight: { [weak self] step in
                    guard let self, let current = self.currentItemForPopover() else { return }
                    self.lightImpact.impactOccurred()
                    self.parent.onAdjustWeight(current.index, step)
                },
                onResetWeight: { [weak self] in
                    guard let self, let current = self.currentItemForPopover() else { return }
                    self.selectionFeedback.selectionChanged()
                    self.parent.onResetWeight(current.index)
                },
                onToggleDisabled: { [weak self] in
                    guard let self, let current = self.currentItemForPopover() else { return }
                    self.selectionFeedback.selectionChanged()
                    self.parent.onToggleDisabled(current.index)
                },
                onDelete: { [weak self] in
                    guard let self, let current = self.currentItemForPopover() else { return }
                    self.lightImpact.impactOccurred()
                    self.dismissPopoverIfNeeded(animated: true)
                    self.parent.onRemoveTag(current.index)
                }
            )

            let hostingController = UIHostingController(rootView: rootView)
            hostingController.sizingOptions = .preferredContentSize
            hostingController.modalPresentationStyle = .popover
            hostingController.view.backgroundColor = .clear

            if let popover = hostingController.popoverPresentationController {
                popover.delegate = self
                popover.permittedArrowDirections = [.up, .down]
                if let cell = collectionView.cellForItem(at: indexPath) {
                    popover.sourceView = cell
                    popover.sourceRect = cell.bounds
                } else {
                    popover.sourceView = collectionView
                    popover.sourceRect = CGRect(
                        x: collectionView.bounds.midX,
                        y: collectionView.bounds.midY,
                        width: 1,
                        height: 1
                    )
                }
            }

            activePopoverTagID = tagID
            activePopoverModel = popoverModel
            presentedPopoverController = hostingController
            parent.onPopoverPresentedChange?(true)

            presenter.present(hostingController, animated: !UIAccessibility.isReduceMotionEnabled)
        }

        func syncPresentedPopoverIfNeeded() {
            guard let activePopoverTagID else { return }
            if let updated = itemsByID[activePopoverTagID] {
                activePopoverModel?.item = updated
                activePopoverModel?.weightStyle = parent.weightStyle
            } else {
                dismissPopoverIfNeeded(animated: true)
            }
        }

        private func currentItemForPopover() -> PromptTagChipRenderItem? {
            guard let activePopoverTagID else { return nil }
            return itemsByID[activePopoverTagID]
        }

        func dismissPopoverIfNeeded(animated: Bool) {
            let hadPopover = activePopoverTagID != nil || presentedPopoverController != nil
            activePopoverTagID = nil
            activePopoverModel = nil
            if let vc = presentedPopoverController, !vc.isBeingDismissed {
                presentedPopoverController = nil
                vc.dismiss(animated: animated)
            } else {
                presentedPopoverController = nil
            }
            if hadPopover, let onChange = parent.onPopoverPresentedChange {
                Task { @MainActor in
                    onChange(false)
                }
            }
        }

        func teardown() {
            popoverDelayTask?.cancel()
            popoverDelayTask = nil
            dismissPopoverIfNeeded(animated: false)
        }

        func adaptivePresentationStyle(
            for controller: UIPresentationController,
            traitCollection: UITraitCollection
        ) -> UIModalPresentationStyle {
            .none
        }

        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            activePopoverTagID = nil
            activePopoverModel = nil
            presentedPopoverController = nil
            parent.onPopoverPresentedChange?(false)
        }

        private func nearestViewController(from view: UIView) -> UIViewController? {
            var responder: UIResponder? = view.next
            while let current = responder {
                if let vc = current as? UIViewController {
                    return vc
                }
                responder = current.next
            }
            return nil
        }
    }
}

/// 承载 `PromptTagCollectionView` 的轻量容器子类，在宽度变化时触发固有尺寸失效以通知 SwiftUI `Form` 精确重算高度。
final class PromptTagContainerCollectionView: UICollectionView {
    private var lastReportedWidth: CGFloat = 0

    override func layoutSubviews() {
        super.layoutSubviews()
        if abs(bounds.width - lastReportedWidth) > 0.5 {
            lastReportedWidth = bounds.width
            collectionViewLayout.invalidateLayout()
            if !isScrollEnabled {
                invalidateIntrinsicContentSize()
            }
        }
    }
}

/// 订阅 `PromptTagPopoverModel` 的 SwiftUI 容器，确保在 Popover 内步进权重/切换禁用态时实时刷新且不重建弹窗。
private struct LiveTagEditPopoverContainer: View {
    let popoverModel: PromptTagPopoverModel
    let tagCatalog: any TagCatalogQuerying
    let onCommitText: (String) -> Void
    let onAdjustWeight: (Int) -> Void
    let onResetWeight: () -> Void
    let onToggleDisabled: () -> Void
    let onDelete: () -> Void

    var body: some View {
        TagEditPopoverView(
            token: popoverModel.item.token,
            weightStyle: popoverModel.weightStyle,
            tagCatalog: tagCatalog,
            initialTranslation: popoverModel.item.translation,
            onCommitText: onCommitText,
            onAdjustWeight: onAdjustWeight,
            onResetWeight: onResetWeight,
            onToggleDisabled: onToggleDisabled,
            onDelete: onDelete
        )
    }
}
