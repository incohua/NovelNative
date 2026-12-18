import NovelCore
import SwiftUI

struct GalleryView: View {
    @Bindable var model: GalleryModel
    var isActiveTab = true
    var supportsImg2Img = true
    var supportsImageTools = true
    let onApplySameStyle: (GalleryRecord) -> Void
    let onOpenRefine: (GalleryRecord) -> Void
    var onOpenArtworkAction: ((GalleryRecord, GalleryArtworkCreationAction) -> Void)? = nil
    let onSaveStylePreset: (GalleryRecord) -> Void
    var onImg2Prompt: (GalleryRecord) -> Void = { _ in }
    var onLocalUpscale: (GalleryRecord) -> Void = { _ in }

    @State private var activeMetadataRecord: GalleryRecord?
    @State private var activeBatchTagTarget: GalleryTagBatchSheetTarget?
    @State private var pendingAfterMetadataDismiss: (() -> Void)?
    @State private var deferredModalTask: Task<Void, Never>?
    @State private var isTagManagerPresented = false
    @State private var fullBleedFrame: CGRect = .zero
    @State private var safeViewportFrame: CGRect = .zero
    @State private var visibleDateRangeTitle: String?
    @State private var batchDeleteFeedbackCount = 0
    @State private var isConfirmingBatchDelete = false
    @Namespace private var galleryGlassNamespace
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isRegularLayout: Bool {
        horizontalSizeClass == .regular
    }

    private var modeTransitionAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.28, extraBounce: 0)
    }

    private var chipAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.2, extraBounce: 0)
    }

    private var visibleItems: [GalleryItem] {
        model.filteredItems
    }

    private var navigationTitle: String {
        guard model.isSelecting else { return String(localized: "图库") }
        if model.selectedIDs.isEmpty {
            return String(localized: "选择项目")
        }
        return String(localized: "已选 \(model.selectedIDs.count.formatted()) 项")
    }

    private var fallbackDateRangeTitle: String? {
        let sample = visibleItems.prefix(12)
        guard let first = sample.first else { return nil }
        var earliest = first.createdAt
        var latest = first.createdAt
        for item in sample.dropFirst() {
            if item.createdAt < earliest { earliest = item.createdAt }
            if item.createdAt > latest { latest = item.createdAt }
        }
        return galleryDateRangeTitle(earliest...latest, calendar: .current, now: .now)
    }

    private var navigationSubtitle: String? {
        guard !model.records.isEmpty, !model.isSelecting else { return nil }
        return visibleDateRangeTitle ?? fallbackDateRangeTitle
    }

    private var gridTopInset: CGFloat {
        guard fullBleedFrame.height > 0, safeViewportFrame.height > 0 else { return 0 }
        return max(0, safeViewportFrame.minY - fullBleedFrame.minY)
    }

    private var gridBottomInset: CGFloat {
        guard fullBleedFrame.height > 0, safeViewportFrame.height > 0 else { return 0 }
        return max(0, fullBleedFrame.maxY - safeViewportFrame.maxY)
    }

    private var isShowingErrorAlert: Binding<Bool> {
        Binding(
            get: { isActiveTab && !model.isViewerPresented && model.errorMessage != nil },
            set: { newValue in
                if !newValue {
                    model.clearError()
                }
            }
        )
    }

    var body: some View {
        GalleryNavigationContainerView(
            isRecordsEmpty: model.records.isEmpty,
            isSelecting: model.isSelecting,
            areAllSelected: model.areAllSelected(in: visibleItems),
            title: navigationTitle,
            subtitle: navigationSubtitle,
            sortOrder: model.displayPreferences.sortOrder,
            gridStyle: model.displayPreferences.gridStyle,
            searchText: model.searchText,
            onSearchTextChanged: { newText in
                if model.searchText != newText {
                    model.searchText = newText
                }
            },
            onSelectSortOrder: { order in
                model.setSortOrder(order)
            },
            onSelectGridStyle: { style in
                model.setGridStyle(style)
            },
            onOpenTagManager: {
                isTagManagerPresented = true
            },
            onEnterSelectionMode: {
                withAnimation(modeTransitionAnimation) {
                    model.enterSelectionMode()
                }
            },
            onExitSelectionMode: {
                isConfirmingBatchDelete = false
                withAnimation(modeTransitionAnimation) {
                    model.exitSelectionMode()
                }
            },
            onToggleSelectAll: {
                withAnimation(chipAnimation) {
                    model.toggleSelectAll(in: visibleItems)
                }
            },
            onViewerPresentationChanged: { presented in
                if model.isViewerPresented != presented {
                    model.isViewerPresented = presented
                }
            }
        ) {
            gridRootContent
        }
        .ignoresSafeArea()
        .sensoryFeedback(.impact(weight: .medium), trigger: batchDeleteFeedbackCount)
        .sensoryFeedback(.success, trigger: model.photoSaveSuccessFeedbackCount)
        .sensoryFeedback(.error, trigger: model.photoSaveErrorFeedbackCount)
        .onAppear {
            if isActiveTab {
                model.loadIfNeeded()
            }
        }
        .onChange(of: isActiveTab) { _, active in
            if active {
                model.loadIfNeeded()
            }
        }
        .onDisappear {
            deferredModalTask?.cancel()
            deferredModalTask = nil
        }
        .sheet(
            item: $activeMetadataRecord,
            onDismiss: {
                guard let action = pendingAfterMetadataDismiss else { return }
                pendingAfterMetadataDismiss = nil
                deferredModalTask?.cancel()
                deferredModalTask = ModalPresentationCoordinator.scheduleAfterDismissal {
                    action()
                    deferredModalTask = nil
                }
            }
        ) { record in
            let liveRecord = model.record(for: record.id) ?? record
            let snapshot = model.decodedSnapshot(for: liveRecord)
            GalleryMetadataSheet(
                record: liveRecord,
                snapshot: snapshot,
                recipeAttribution: model.effectiveRecipeAttribution(for: liveRecord, snapshot: snapshot),
                onApplySameStyle: { selected in
                    pendingAfterMetadataDismiss = {
                        onApplySameStyle(selected)
                    }
                    activeMetadataRecord = nil
                },
                onReplicateStyle: onOpenArtworkAction.map { handler in
                    { selected, includeArtistTags in
                        pendingAfterMetadataDismiss = {
                            handler(selected, .replicateStyle(includeArtistTags: includeArtistTags))
                        }
                        activeMetadataRecord = nil
                    }
                },
                onFilterByRecipe: { recipe in
                    pendingAfterMetadataDismiss = {
                        withAnimation(chipAnimation) {
                            model.selectRecipeFilter(recipe)
                        }
                    }
                    activeMetadataRecord = nil
                },
                onEditTags: {
                    let recordID = liveRecord.id
                    pendingAfterMetadataDismiss = {
                        activeBatchTagTarget = GalleryTagBatchSheetTarget(recordIDs: [recordID])
                    }
                    activeMetadataRecord = nil
                },
                onRemoveTag: { tag in
                    model.removeBatchTag(tag, from: [liveRecord.id])
                }
            )
        }
        .sheet(item: $activeBatchTagTarget) { target in
            GalleryTagEditorSheet(model: model, targetIDs: target.recordIDs)
        }
        .sheet(isPresented: $isTagManagerPresented) {
            GalleryTagManagerSheet(model: model)
        }
        .alert("操作失败", isPresented: isShowingErrorAlert) {
            Button("好", role: .cancel) {
                model.clearError()
            }
        } message: {
            if let message = model.errorMessage {
                Text(message)
            }
        }
    }

    private var gridRootContent: some View {
        ZStack {
            if model.records.isEmpty {
                ContentUnavailableView("暂无作品", systemImage: AppSymbols.galleryEmpty)
                    .transition(.opacity)
            } else {
                GalleryCollectionGridView(
                    model: model,
                    items: model.filteredItems,
                    structureVersion: model.gridStructureVersion,
                    contentMutationVersion: model.gridContentMutationVersion,
                    lastMutatedItemIDs: model.lastMutatedItemIDs,
                    selectedFilter: model.selectedFilter,
                    selectedCustomTags: model.selectedCustomTags,
                    selectedRecipeFilter: model.selectedRecipeFilter,
                    sortOrder: model.displayPreferences.sortOrder,
                    gridStyle: model.displayPreferences.gridStyle,
                    gridZoomLevel: model.gridZoomLevel,
                    isSelecting: model.isSelecting,
                    selectedIDs: model.selectedIDs,
                    copiedTagsCount: model.copiedTags.count,
                    additionalTopInset: gridTopInset,
                    additionalBottomInset: gridBottomInset,
                    onGridZoomLevelChanged: { level in
                        model.setGridZoomLevel(level)
                    },
                    onVisibleDateRangeChanged: { range in
                        updateVisibleDateRangeTitle(range)
                    },
                    onToggleSelection: { id in
                        model.toggleSelection(for: id)
                    },
                    onApplySelectionRange: { anchorID, currentID, baseline, shouldSelect in
                        model.applySelectionRange(
                            from: anchorID,
                            to: currentID,
                            baselineSelection: baseline,
                            selecting: shouldSelect
                        )
                    },
                    onToggleFavorite: { id in
                        model.toggleFavorite(id: id)
                    },
                    onEditTags: { id in
                        activeBatchTagTarget = GalleryTagBatchSheetTarget(recordIDs: [id])
                    },
                    onCopyTags: { item in
                        model.copyTags(from: item)
                    },
                    onPasteTags: { id in
                        model.pasteCopiedTags(to: [id])
                    },
                    onSaveStylePreset: onSaveStylePreset,
                    onShowMetadata: { record in
                        activeMetadataRecord = record
                    },
                    onApplySameStyle: onApplySameStyle,
                    onOpenRefine: onOpenRefine,
                    supportsImg2Img: supportsImg2Img,
                    supportsImageTools: supportsImageTools,
                    onOpenArtworkAction: onOpenArtworkAction ?? { record, action in
                        if action == .refine {
                            onOpenRefine(record)
                        }
                    },
                    onImg2Prompt: onImg2Prompt,
                    onLocalUpscale: onLocalUpscale,
                    onDeleteRecord: { id in
                        deleteRecord(id)
                    },
                    onViewerPresentationChanged: { presented in
                        if model.isViewerPresented != presented {
                            model.isViewerPresented = presented
                        }
                    }
                )
                .ignoresSafeArea(.container, edges: [.top, .bottom])
                .overlay {
                    if visibleItems.isEmpty {
                        filteredEmptyOverlay
                            .transition(.opacity)
                    }
                }
                .animation(modeTransitionAnimation, value: visibleItems.isEmpty)
                .transition(.opacity)
            }

            // 全出血探针：onGeometryChange 必须位于 ignoresSafeArea 之前，才能捕获包含顶栏/底栏区域在内的物理容器边界
            Color.clear
                .allowsHitTesting(false)
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .global)
                } action: { newFrame in
                    fullBleedFrame = newFrame
                }
                .ignoresSafeArea(.container, edges: [.top, .bottom])

            // 透明安全区探针：精确量化导航栏 + 搜索栏 + 顶部/底部液态玻璃条与底栏占高，确保网格透底滚动且首行零裁切
            Color.clear
                .allowsHitTesting(false)
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .global)
                } action: { newFrame in
                    safeViewportFrame = newFrame
                }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground).ignoresSafeArea())
        .appTopFilterBar(isRegularLayout: isRegularLayout) {
            if !model.records.isEmpty {
                filterStrip
                    .transition(.opacity)
            }
        }
        .safeAreaBar(edge: .bottom) {
            VStack(spacing: 8) {
                if let pendingDeletion = model.pendingDeletion {
                    UndoToastBanner(
                        message: pendingDeletion.bannerMessage,
                        undoAccessibilityIdentifier: AccessibilityID.Gallery.undoDeleteButton,
                        onUndo: undoPendingDeletion,
                        onDismiss: commitPendingDeletion
                    )
                }

                if model.isSelecting {
                    selectionBatchBar
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .opacity.combined(with: .move(edge: .bottom))
                        )
                }
            }
            .padding(.bottom, !model.isSelecting && model.pendingDeletion != nil ? 8 : 0)
        }
        .animation(modeTransitionAnimation, value: model.isSelecting)
        .animation(modeTransitionAnimation, value: model.records.isEmpty)
        .animation(modeTransitionAnimation, value: model.pendingDeletion?.id)
    }

    @ViewBuilder
    private var filteredEmptyOverlay: some View {
        if !model.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ContentUnavailableView.search(text: model.searchText)
        } else {
            ContentUnavailableView("无匹配作品", systemImage: AppSymbols.filterEmpty)
        }
    }

    private var filterStrip: some View {
        ScrollView(.horizontal) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(GalleryFilter.allCases, id: \.self) { filter in
                        let isSelected =
                            model.selectedFilter == filter
                            && model.selectedCustomTags.isEmpty
                            && model.selectedRecipeFilter == nil
                        Button {
                            withAnimation(chipAnimation) {
                                model.selectedFilter = filter
                                model.clearCustomTagFilters()
                                model.clearRecipeFilter()
                            }
                        } label: {
                            Text(filter.title)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(isSelected ? .white : .primary)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .contentShape(.capsule)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(
                            isSelected ? .regular.tint(.accentColor).interactive() : .regular.interactive(),
                            in: .capsule
                        )
                    }

                    if let activeRecipe = model.selectedRecipeFilter {
                        let count = model.recipeCount(for: activeRecipe.id)
                        Button {
                            withAnimation(chipAnimation) {
                                model.clearRecipeFilter()
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: AppSymbols.stylePreset)
                                    .font(.caption.weight(.semibold))
                                Text(activeRecipe.name)
                                    .lineLimit(1)
                                Text(count.formatted())
                                    .font(.caption2.weight(.medium))
                                    .monospacedDigit()
                                    .opacity(0.85)
                                Image(systemName: AppSymbols.clearCircle)
                                    .font(.caption)
                                    .opacity(0.8)
                            }
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .contentShape(.capsule)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.tint(Color.accentColor.opacity(0.22)).interactive(), in: .capsule)
                        .accessibilityLabel("取消配方筛选 \(activeRecipe.name)")
                        .accessibilityIdentifier(AccessibilityID.Gallery.activeRecipeFilterChip)
                    }

                    if model.allCustomTags.isEmpty {
                        Button {
                            isTagManagerPresented = true
                        } label: {
                            Label("标签", systemImage: AppSymbols.tag)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 7)
                                .contentShape(.capsule)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .capsule)
                    } else {
                        ForEach(model.filterStripTags, id: \.self) { tag in
                            let isSelected = model.selectedCustomTags.contains(tag)
                            let count = model.customTagCount(for: tag)
                            Button {
                                withAnimation(chipAnimation) {
                                    model.toggleCustomTagFilter(tag)
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Text("#\(tag)")
                                    Text(count.formatted())
                                        .font(.caption2.weight(.medium))
                                        .monospacedDigit()
                                        .opacity(isSelected ? 0.85 : 0.65)
                                }
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 7)
                                .contentShape(.capsule)
                            }
                            .buttonStyle(.plain)
                            .glassEffect(
                                isSelected
                                    ? .regular.tint(Color.accentColor.opacity(0.22)).interactive()
                                    : .regular.interactive(),
                                in: .capsule
                            )
                        }

                        Button {
                            isTagManagerPresented = true
                        } label: {
                            Image(systemName: AppSymbols.add)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 7)
                                .contentShape(.capsule)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .capsule)
                        .accessibilityLabel("标签")
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }

    private var selectionBatchBar: some View {
        let hasSelection = !model.selectedIDs.isEmpty
        return GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                Button {
                    presentBatchShareSheet()
                } label: {
                    Image(systemName: AppSymbols.share)
                        .font(.body.weight(.medium))
                        .foregroundStyle(hasSelection ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                        .frame(width: 48, height: 48)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .disabled(!hasSelection)
                .accessibilityLabel("批量分享")
                .glassEffect(hasSelection ? .regular.interactive() : .regular, in: .circle)
                .glassEffectID("selection-share-action", in: galleryGlassNamespace)

                HStack(spacing: 0) {
                    Button {
                        model.toggleFavoriteForSelected()
                    } label: {
                        Image(
                            systemName: model.allSelectedAreFavorited
                                ? AppSymbols.favoriteFilled : AppSymbols.favorite
                        )
                        .font(.body.weight(.medium))
                        .foregroundStyle(
                            !hasSelection
                                ? AnyShapeStyle(.tertiary)
                                : (model.allSelectedAreFavorited
                                    ? AnyShapeStyle(.red)
                                    : AnyShapeStyle(.primary))
                        )
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(!hasSelection)
                    .accessibilityLabel("批量收藏")

                    Button {
                        Task {
                            await model.saveSelectedToPhotos()
                        }
                    } label: {
                        Image(systemName: AppSymbols.save)
                            .font(.body.weight(.medium))
                            .foregroundStyle(hasSelection && !model.isSavingPhotos ? .primary : .tertiary)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(!hasSelection || model.isSavingPhotos)
                    .accessibilityLabel("批量保存到相册")

                    Button {
                        activeBatchTagTarget = GalleryTagBatchSheetTarget(recordIDs: model.selectedIDs)
                    } label: {
                        Image(systemName: AppSymbols.tag)
                            .font(.body.weight(.medium))
                            .foregroundStyle(hasSelection ? .primary : .tertiary)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(!hasSelection)
                    .accessibilityLabel("批量打标")
                }
                .glassEffect(hasSelection ? .regular.interactive() : .regular, in: .capsule)
                .glassEffectID("selection-primary-actions", in: galleryGlassNamespace)

                Button {
                    isConfirmingBatchDelete = true
                } label: {
                    Image(systemName: AppSymbols.delete)
                        .font(.body.weight(.medium))
                        .foregroundStyle(hasSelection ? AnyShapeStyle(.red) : AnyShapeStyle(.tertiary))
                        .frame(width: 48, height: 48)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .disabled(!hasSelection)
                .glassEffect(hasSelection ? .regular.interactive() : .regular, in: .circle)
                .glassEffectID("selection-delete-action", in: galleryGlassNamespace)
                .anchoredDestructiveActionSheet(
                    isPresented: $isConfirmingBatchDelete,
                    title: String(localized: "删除选中的 \(model.selectedIDs.count.formatted()) 张作品？"),
                    confirmTitle: String(localized: "删除作品"),
                    onConfirm: deleteSelectedRecords
                )
                .onChange(of: hasSelection) { _, newValue in
                    if !newValue {
                        isConfirmingBatchDelete = false
                    }
                }
                .accessibilityLabel("删除所选")
            }
        }
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    /// 把网格上报的可见日期范围格式化为顶栏副标题文案；文案不变时不写状态，避免滚动中每帧重算 body。
    private func updateVisibleDateRangeTitle(_ range: ClosedRange<Date>?) {
        guard let range else {
            if model.records.isEmpty {
                visibleDateRangeTitle = nil
            }
            return
        }
        let title = galleryDateRangeTitle(range, calendar: .current, now: .now)
        if visibleDateRangeTitle != title {
            visibleDateRangeTitle = title
        }
    }

    private func deleteRecord(_ id: UUID) {
        if activeMetadataRecord?.id == id {
            activeMetadataRecord = nil
        }
        withAnimation(modeTransitionAnimation) {
            model.deleteRecordsWithUndo(ids: [id])
        }
    }

    private func deleteSelectedRecords() {
        batchDeleteFeedbackCount += 1
        withAnimation(modeTransitionAnimation) {
            Self.performUndoableBatchDelete(on: model)
        }
    }

    private func undoPendingDeletion() {
        withAnimation(modeTransitionAnimation) {
            _ = model.undoPendingDeletion()
        }
    }

    private func commitPendingDeletion() {
        withAnimation(modeTransitionAnimation) {
            model.commitPendingDeletion()
        }
    }

    /// 仅在点击批量分享时按需构造待分享文件列表并呈现原生 `UIActivityViewController`，避免多选拖选期间每帧 O(N) 分配。
    private func presentBatchShareSheet() {
        let items = model.shareActivityItemsForSelected()
        guard !items.isEmpty,
            let root = ModalPresentationCoordinator.activeRootViewController()
        else {
            return
        }
        var presenter = root
        while let presented = presenter.presentedViewController, !presented.isBeingDismissed {
            presenter = presented
        }
        let activityController = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let popover = activityController.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(
                x: presenter.view.bounds.midX,
                y: max(44, presenter.view.bounds.maxY - 88),
                width: 1,
                height: 1
            )
            popover.permittedArrowDirections = .down
        }
        presenter.present(activityController, animated: true)
    }

    /// 执行当前所选作品的立即批量删除（供需要同步落盘的测试调用）。
    static func performBatchDelete(on model: GalleryModel) {
        model.deleteSelectedRecords()
        if model.filteredItems.isEmpty {
            model.exitSelectionMode()
        }
    }

    /// 执行当前所选作品的可撤销批量删除；若当前可见列表已被删空，同步平滑退出多选态。
    static func performUndoableBatchDelete(on model: GalleryModel) {
        model.deleteSelectedRecordsWithUndo()
        if model.filteredItems.isEmpty {
            model.exitSelectionMode()
        }
    }
}

#if DEBUG
    #Preview {
        let app = AppModel(dependencies: .preview())
        GalleryView(
            model: app.gallery,
            onApplySameStyle: app.applySameStyleFromGallery,
            onOpenRefine: app.openRefineFromGallery,
            onSaveStylePreset: { _ in }
        )
    }
#endif
