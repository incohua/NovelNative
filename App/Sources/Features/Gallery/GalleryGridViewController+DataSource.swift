import CHTCollectionViewWaterfallLayout
import NovelCore
import Nuke
import UIKit

extension GalleryGridViewController {
    // MARK: - UICollectionViewDelegate

    func collectionView(_ collectionView: UICollectionView, didHighlightItemAt indexPath: IndexPath) {
        guard !isSelecting,
            let id = dataSource.itemIdentifier(for: indexPath),
            let item = itemsByID[id]
        else {
            return
        }
        prewarmFullImages(for: [item], primaryFileName: item.fileName)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let id = dataSource.itemIdentifier(for: indexPath) else { return }
        if isSelecting {
            selectionFeedback.selectionChanged()
            selectionFeedback.prepare()
            onToggleSelection(id)
        } else {
            presentViewer(for: id)
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard !isSelecting,
            let indexPath = indexPaths.first,
            let id = dataSource.itemIdentifier(for: indexPath),
            let item = itemsByID[id]
        else {
            return nil
        }

        isContextMenuInteractionActive = true
        pendingContextMenuAction = nil

        return UIContextMenuConfiguration(
            identifier: id as NSUUID,
            previewProvider: nil
        ) { [weak self] _ in
            self?.makeContextMenu(for: item)
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfiguration configuration: UIContextMenuConfiguration,
        highlightPreviewForItemAt indexPath: IndexPath
    ) -> UITargetedPreview? {
        makeTargetedPreview(at: indexPath)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfiguration configuration: UIContextMenuConfiguration,
        dismissalPreviewForItemAt indexPath: IndexPath
    ) -> UITargetedPreview? {
        makeTargetedPreview(at: indexPath)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        willEndContextMenuInteraction configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        if let animator {
            animator.addCompletion { [weak self] in
                self?.finishContextMenuInteraction()
            }
        } else {
            Task { @MainActor [weak self] in
                self?.finishContextMenuInteraction()
            }
        }
    }

    // MARK: - UICollectionViewDataSourcePrefetching

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        let requests = indexPaths.compactMap { indexPath -> ImageRequest? in
            guard let id = dataSource.itemIdentifier(for: indexPath), let item = itemsByID[id] else {
                return nil
            }
            return GalleryImagePipeline.thumbnailRequest(
                fileName: item.fileName,
                imageFiles: model.imageFiles,
                maxPixelSize: thumbnailMaxPixelSize(for: item)
            )
        }
        if !requests.isEmpty {
            prefetcher.startPrefetching(with: requests)
        }
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        let requests = indexPaths.compactMap { indexPath -> ImageRequest? in
            guard let id = dataSource.itemIdentifier(for: indexPath), let item = itemsByID[id] else {
                return nil
            }
            return GalleryImagePipeline.thumbnailRequest(
                fileName: item.fileName,
                imageFiles: model.imageFiles,
                maxPixelSize: thumbnailMaxPixelSize(for: item)
            )
        }
        if !requests.isEmpty {
            prefetcher.stopPrefetching(with: requests)
        }
    }

    // MARK: - Context Menu

    private func makeContextMenu(for item: GalleryItem) -> UIMenu {
        var primaryActions: [UIMenuElement] = [
            UIAction(
                title: item.isFavorite ? String(localized: "取消收藏") : String(localized: "收藏"),
                image: UIImage(systemName: item.isFavorite ? AppSymbols.unfavorite : AppSymbols.favorite)
            ) { [weak self] _ in
                self?.onToggleFavorite(item.id)
            },
            UIAction(
                title: String(localized: "标签…"),
                image: UIImage(systemName: AppSymbols.tag)
            ) { [weak self] _ in
                self?.deferAfterContextMenu {
                    self?.onEditTags(item.id)
                }
            },
        ]

        if !item.customTags.isEmpty {
            primaryActions.append(
                UIAction(
                    title: String(localized: "复制标签"),
                    image: UIImage(systemName: AppSymbols.copy)
                ) { [weak self] _ in
                    self?.notificationFeedback.notificationOccurred(.success)
                    self?.onCopyTags(item)
                }
            )
        }

        if copiedTagsCount > 0 {
            primaryActions.append(
                UIAction(
                    title: String(localized: "粘贴标签（\(copiedTagsCount.formatted())）"),
                    image: UIImage(systemName: AppSymbols.pasteboard)
                ) { [weak self] _ in
                    self?.notificationFeedback.notificationOccurred(.success)
                    self?.onPasteTags(item.id)
                }
            )
        }

        primaryActions.append(contentsOf: [
            UIAction(
                title: String(localized: "本地放大…"),
                image: UIImage(systemName: AppSymbols.upscale)
            ) { [weak self] _ in
                self?.deferAfterContextMenu {
                    guard let self, let record = self.model.record(for: item.id) else { return }
                    self.onLocalUpscale(record)
                }
            },
            UIAction(
                title: String(localized: "存为配方…"),
                image: UIImage(systemName: AppSymbols.stylePreset)
            ) { [weak self] _ in
                self?.deferAfterContextMenu {
                    guard let self, let record = self.model.record(for: item.id) else { return }
                    self.onSaveStylePreset(record)
                }
            },
            UIAction(
                title: String(localized: "看图反推…"),
                image: UIImage(systemName: AppSymbols.img2Prompt)
            ) { [weak self] _ in
                self?.deferAfterContextMenu {
                    guard let self, let record = self.model.record(for: item.id) else { return }
                    self.onImg2Prompt(record)
                }
            },
            UIAction(
                title: String(localized: "生成信息"),
                image: UIImage(systemName: AppSymbols.info)
            ) { [weak self] _ in
                self?.deferAfterContextMenu {
                    guard let self, let record = self.model.record(for: item.id) else { return }
                    self.onShowMetadata(record)
                }
            },
            UIAction(
                title: String(localized: "同款生成"),
                image: UIImage(systemName: AppSymbols.sparkles)
            ) { [weak self] _ in
                self?.deferAfterContextMenu {
                    guard let self, let record = self.model.record(for: item.id) else { return }
                    self.onApplySameStyle(record)
                }
            },
        ])

        let confirmDeleteAction = UIAction(
            title: String(localized: "确认删除"),
            image: UIImage(systemName: AppSymbols.delete),
            attributes: .destructive
        ) { [weak self] _ in
            self?.deferAfterContextMenu {
                self?.mediumImpactFeedback.impactOccurred()
                self?.onDeleteRecord(item.id)
            }
        }
        let deleteMenu = UIMenu(
            title: String(localized: "删除…"),
            image: UIImage(systemName: AppSymbols.delete),
            options: .destructive,
            children: [confirmDeleteAction]
        )
        let destructiveGroup = UIMenu(title: "", options: .displayInline, children: [deleteMenu])
        primaryActions.append(destructiveGroup)

        return UIMenu(title: "", children: primaryActions)
    }

    private func deferAfterContextMenu(_ action: @escaping () -> Void) {
        if isContextMenuInteractionActive {
            pendingContextMenuAction = action
        } else {
            action()
        }
    }

    private func finishContextMenuInteraction() {
        isContextMenuInteractionActive = false
        guard let deferredAction = pendingContextMenuAction else { return }
        pendingContextMenuAction = nil
        deferredAction()
    }

    private func makeTargetedPreview(at indexPath: IndexPath) -> UITargetedPreview? {
        guard let cell = collectionView.cellForItem(at: indexPath) else { return nil }
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = UIBezierPath(
            roundedRect: cell.contentView.bounds,
            cornerRadius: 16
        )
        return UITargetedPreview(view: cell.contentView, parameters: parameters)
    }

    // MARK: - CHTCollectionViewDelegateWaterfallLayout

    /// 只给出「宽 1、高 = 钳位后高宽比」，实际宽度与高度由布局按列宽换算。
    /// 经由数据源取 ID 再查条目：diffable 应用期间 `items` 可能已是新数组，而快照仍是旧的。
    func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
        CGSize(width: 1, height: heightRatio(at: indexPath))
    }

    func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        columnCountFor section: Int
    ) -> Int {
        gridZoomLevel.columnCount(for: collectionView.bounds.width)
    }

    private func heightRatio(at indexPath: IndexPath) -> CGFloat {
        guard let id = dataSource.itemIdentifier(for: indexPath), let item = itemsByID[id] else { return 1 }
        return GalleryAspectGridMetrics.heightRatio(width: item.width, height: item.height)
    }

    var resolvedDisplayScale: CGFloat {
        let sceneScale = view.window?.windowScene?.screen.scale ?? 0
        if sceneScale > 0 { return sceneScale }
        let traitScale = collectionView.traitCollection.displayScale
        return traitScale > 0 ? traitScale : 3
    }
}
