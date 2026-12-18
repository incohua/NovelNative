import NovelCore
import SwiftUI
import UIKit

extension GalleryGridViewController {
    // MARK: - Native iOS 26 Fluid Zoom Viewer Push/Pop

    func presentViewer(for id: UUID) {
        guard presentedViewController == nil, let targetItem = itemsByID[id] else { return }
        if let activeViewer = navigationController?.topViewController as? any GalleryViewerPresentingController,
            activeViewer.activeRecordID == id
        {
            return
        }

        // 推入大图前即刻预热当前目标（veryHigh）及左右相邻页（high），通过 DiffableDataSource O(1) 定位下标
        var itemsToPrewarm: [GalleryItem] = [targetItem]
        if let idx = dataSource.indexPath(for: id)?.item {
            for offset in [-1, 1] {
                let neighborIdx = idx + offset
                if items.indices.contains(neighborIdx) {
                    itemsToPrewarm.append(items[neighborIdx])
                }
            }
        }
        prewarmFullImages(for: itemsToPrewarm, primaryFileName: targetItem.fileName)

        let sessionState = GalleryViewerSessionState(currentRecordID: id)
        let chromeHandler = GalleryViewerChromeHandler()

        let viewerView = GalleryViewerView(
            model: model,
            sessionState: sessionState,
            onApplySameStyle: { [weak self] record in
                self?.onApplySameStyle(record)
            },
            onReplicateStyle: { [weak self] record, includeArtistTags in
                self?.onOpenArtworkAction?(record, .replicateStyle(includeArtistTags: includeArtistTags))
            },
            onDismiss: { [weak self] postAction in
                self?.popViewer(then: postAction)
            },
            onChromeVisibilityChanged: { visible, animated in
                chromeHandler.onChromeVisibilityChanged?(visible, animated)
            }
        )

        let viewerHost = GalleryViewerHostingController(
            rootView: viewerView,
            sessionState: sessionState,
            onBack: { [weak self] in
                self?.popViewer(then: nil)
            },
            makeMoreMenu: { [weak self, weak sessionState] in
                guard let self, let sessionState else { return [] }
                return self.makeViewerMoreMenuElements(for: sessionState)
            }
        )
        chromeHandler.onChromeVisibilityChanged = { [weak viewerHost] visible, animated in
            viewerHost?.setChromeVisible(visible, animated: animated)
        }

        let zoomOptions = UIViewController.Transition.ZoomOptions()
        zoomOptions.dimmingColor = UIColor.black.withAlphaComponent(0.92)
        zoomOptions.interactiveDismissShouldBegin = { [weak sessionState] context in
            guard let sessionState else { return context.willBegin }
            return context.willBegin && !sessionState.isZoomed
        }
        zoomOptions.alignmentRectProvider = { [weak self, weak sessionState] context in
            if let liveRect = sessionState?.currentImageFrameInView?(context.zoomedViewController.view),
                !liveRect.isEmpty
            {
                return liveRect
            }
            guard
                let self,
                let currentID = sessionState?.zoomTargetRecordID ?? sessionState?.currentRecordID,
                let item = self.itemsByID[currentID],
                item.width > 0,
                item.height > 0
            else {
                return nil
            }
            let bounds = context.zoomedViewController.view.bounds
            guard bounds.width > 0, bounds.height > 0 else { return nil }
            let imageSize = CGSize(width: CGFloat(item.width), height: CGFloat(item.height))
            let fitScale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
            let fittedSize = CGSize(
                width: imageSize.width * fitScale,
                height: imageSize.height * fitScale
            )
            return CGRect(
                x: (bounds.width - fittedSize.width) * 0.5,
                y: (bounds.height - fittedSize.height) * 0.5,
                width: fittedSize.width,
                height: fittedSize.height
            )
        }
        viewerHost.preferredTransition = .zoom(options: zoomOptions) { [weak self, weak sessionState] _ in
            guard let self,
                let currentID = sessionState?.zoomTargetRecordID ?? sessionState?.currentRecordID
            else {
                return nil
            }
            return self.transitionSourceView(for: currentID)
        }

        if let navigationController {
            navigationController.pushViewController(viewerHost, animated: true)
        } else {
            onViewerPresentationChanged(true)
            viewerHost.onFallbackModalDismiss = { [weak self] in
                self?.onViewerPresentationChanged(false)
            }
            present(viewerHost, animated: true)
        }
    }

    private func popViewer(then postAction: (() -> Void)?) {
        if let navigationController, navigationController.viewControllers.count > 1 {
            navigationController.popViewController(animated: true)
            guard let postAction else { return }
            if let coordinator = navigationController.transitionCoordinator {
                coordinator.animate(alongsideTransition: nil) { context in
                    if !context.isCancelled {
                        postAction()
                    }
                }
            } else {
                postAction()
            }
            return
        }

        if let presented = presentedViewController {
            presented.dismiss(animated: true) { [weak self] in
                self?.onViewerPresentationChanged(false)
                postAction?()
            }
            return
        }

        postAction?()
    }

    private func dispatchViewerArtworkAction(
        _ record: GalleryRecord,
        action: GalleryArtworkCreationAction
    ) {
        popViewer { [weak self] in
            guard let self else { return }
            if let onOpenArtworkAction = self.onOpenArtworkAction {
                onOpenArtworkAction(record, action)
            } else if action == .refine {
                self.onOpenRefine(record)
            }
        }
    }

    private func makeViewerMoreMenuElements(for sessionState: GalleryViewerSessionState) -> [UIMenuElement] {
        guard
            let targetID = sessionState.currentRecordID ?? sessionState.zoomTargetRecordID,
            let record = model.record(for: targetID)
        else {
            return []
        }

        var groups: [UIMenuElement] = []

        var creationChildren: [UIMenuElement] = []
        if supportsImg2Img {
            creationChildren.append(contentsOf: [
                UIAction(
                    title: String(localized: "画面增强…"),
                    image: UIImage(systemName: AppSymbols.enhance)
                ) { [weak self] _ in
                    self?.dispatchViewerArtworkAction(record, action: .enhance)
                },
                UIAction(
                    title: String(localized: "局部重绘…"),
                    image: UIImage(systemName: AppSymbols.inpaint)
                ) { [weak self] _ in
                    self?.dispatchViewerArtworkAction(record, action: .inpaint)
                },
                UIAction(
                    title: String(localized: "涂鸦与扩图…"),
                    image: UIImage(systemName: AppSymbols.sketchCanvas)
                ) { [weak self] _ in
                    self?.dispatchViewerArtworkAction(record, action: .sketch)
                },
                UIAction(
                    title: String(localized: "生成变体"),
                    image: UIImage(systemName: AppSymbols.variations)
                ) { [weak self] _ in
                    self?.dispatchViewerArtworkAction(record, action: .variations)
                },
            ])
        }
        if supportsImageTools {
            creationChildren.append(
                UIAction(
                    title: String(localized: "精修工具…"),
                    image: UIImage(systemName: AppSymbols.refine)
                ) { [weak self] _ in
                    self?.dispatchViewerArtworkAction(record, action: .refine)
                }
            )
        }
        creationChildren.append(
            UIAction(
                title: String(localized: "本地放大…"),
                image: UIImage(systemName: AppSymbols.upscale)
            ) { [weak self] _ in
                self?.popViewer { [weak self] in
                    self?.onLocalUpscale(record)
                }
            }
        )
        if !creationChildren.isEmpty {
            groups.append(
                UIMenu(title: "", options: .displayInline, children: creationChildren)
            )
        }

        let presetAction = UIAction(
            title: String(localized: "存为配方…"),
            image: UIImage(systemName: AppSymbols.stylePreset)
        ) { [weak self] _ in
            self?.popViewer { [weak self] in
                self?.onSaveStylePreset(record)
            }
        }

        let img2PromptAction = UIAction(
            title: String(localized: "看图反推…"),
            image: UIImage(systemName: AppSymbols.img2Prompt)
        ) { [weak self] _ in
            self?.popViewer { [weak self] in
                self?.onImg2Prompt(record)
            }
        }

        groups.append(
            UIMenu(title: "", options: .displayInline, children: [presetAction, img2PromptAction])
        )

        let tagsAction = UIAction(
            title: String(localized: "标签…"),
            image: UIImage(systemName: AppSymbols.tag)
        ) { [weak sessionState] _ in
            sessionState?.requestedTagEditorRecordID = targetID
        }

        let metadataAction = UIAction(
            title: String(localized: "生成信息"),
            image: UIImage(systemName: AppSymbols.info)
        ) { [weak sessionState] _ in
            sessionState?.requestedMetadataRecordID = targetID
        }

        groups.append(
            UIMenu(title: "", options: .displayInline, children: [tagsAction, metadataAction])
        )

        return groups
    }

    private func transitionSourceView(for id: UUID) -> UIView? {
        guard let indexPath = dataSource.indexPath(for: id) else {
            return nil
        }
        let visibleMinY = collectionView.contentOffset.y + collectionView.contentInset.top
        let visibleMaxY =
            collectionView.contentOffset.y
            + collectionView.bounds.height
            - collectionView.contentInset.bottom
        if let visibleCell = collectionView.cellForItem(at: indexPath) as? GalleryCollectionViewCell,
            visibleCell.frame.maxY > visibleMinY + 8,
            visibleCell.frame.minY < visibleMaxY - 8
        {
            return visibleCell.zoomTransitionSourceView
        }
        collectionView.scrollToItem(at: indexPath, at: .centeredVertically, animated: false)
        collectionView.layoutIfNeeded()
        if let cell = collectionView.cellForItem(at: indexPath) as? GalleryCollectionViewCell {
            return cell.zoomTransitionSourceView
        }
        return collectionView.cellForItem(at: indexPath)?.contentView
    }
}

private final class GalleryViewerChromeHandler {
    var onChromeVisibilityChanged: ((Bool, Bool) -> Void)?
}

private final class GalleryViewerHostingController<Content: View>: UIHostingController<Content>,
    GalleryViewerPresentingController
{
    let sessionState: GalleryViewerSessionState
    var onFallbackModalDismiss: (() -> Void)?

    private var chromeVisible = true
    private let onBack: () -> Void
    private let makeMoreMenu: () -> [UIMenuElement]

    var activeRecordID: UUID? {
        sessionState.zoomTargetRecordID ?? sessionState.currentRecordID
    }

    override var prefersStatusBarHidden: Bool {
        !chromeVisible
    }

    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation {
        .fade
    }

    init(
        rootView: Content,
        sessionState: GalleryViewerSessionState,
        onBack: @escaping () -> Void,
        makeMoreMenu: @escaping () -> [UIMenuElement]
    ) {
        self.sessionState = sessionState
        self.onBack = onBack
        self.makeMoreMenu = makeMoreMenu
        super.init(rootView: rootView)
        overrideUserInterfaceStyle = .dark
        navigationItem.hidesBackButton = true
        navigationItem.largeTitleDisplayMode = .never
        let transparentAppearance = UINavigationBarAppearance()
        transparentAppearance.configureWithTransparentBackground()
        navigationItem.standardAppearance = transparentAppearance
        navigationItem.scrollEdgeAppearance = transparentAppearance
        navigationItem.compactAppearance = transparentAppearance
        navigationItem.compactScrollEdgeAppearance = transparentAppearance
        configureNavigationItems()
    }

    @available(*, unavailable)
    @MainActor @preconcurrency required dynamic init?(coder aDecoder: NSCoder) {
        nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(!chromeVisible, animated: animated)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if navigationController == nil && (isBeingDismissed || presentingViewController == nil) {
            onFallbackModalDismiss?()
        }
    }

    func setChromeVisible(_ visible: Bool, animated: Bool) {
        guard chromeVisible != visible else { return }
        chromeVisible = visible
        navigationController?.setNavigationBarHidden(!visible, animated: animated)
        if animated {
            UIView.animate(withDuration: 0.2) {
                self.setNeedsStatusBarAppearanceUpdate()
            }
        } else {
            setNeedsStatusBarAppearanceUpdate()
        }
    }

    private func configureNavigationItems() {
        let backAction = UIAction(
            title: String(localized: "返回"),
            image: UIImage(systemName: AppSymbols.back)
        ) { [weak self] _ in
            self?.onBack()
        }
        let backItem = UIBarButtonItem(primaryAction: backAction)
        backItem.accessibilityLabel = String(localized: "返回")
        navigationItem.leftBarButtonItem = backItem

        let deferredMenu = UIDeferredMenuElement.uncached { [weak self] completion in
            completion(self?.makeMoreMenu() ?? [])
        }
        let moreItem = UIBarButtonItem(
            title: String(localized: "更多操作"),
            image: UIImage(systemName: AppSymbols.more),
            menu: UIMenu(title: "", children: [deferredMenu])
        )
        moreItem.accessibilityLabel = String(localized: "更多操作")
        navigationItem.rightBarButtonItem = moreItem
    }
}
