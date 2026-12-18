import NovelCore
import SwiftUI

/// 图库全屏大图浏览器：
/// 由外层 `GalleryNavigationController` 以原生 `pushViewController` + `.zoom` 推入，
/// 内部以独立子视图隔离 `sessionState.currentRecordID` 订阅，避免横滑切页触发分页容器重建。
struct GalleryViewerView: View {
    @Bindable var model: GalleryModel
    let sessionState: GalleryViewerSessionState
    let onApplySameStyle: (GalleryRecord) -> Void
    var onReplicateStyle: ((GalleryRecord, Bool) -> Void)? = nil
    let onDismiss: ((() -> Void)?) -> Void
    var onChromeVisibilityChanged: (Bool, Bool) -> Void = { _, _ in }

    @State private var isChromeVisible = true
    @State private var isInspectorPresented = false
    @State private var activeMetadataRecord: GalleryRecord?
    @State private var activeTagEditorID: UUID?
    @State private var pendingAfterMetadataDismiss: (() -> Void)?
    @State private var deferredModalTask: Task<Void, Never>?
    @State private var deleteFeedbackCount = 0
    @State private var keyboardNavigationVersion = 0
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isRegularLayout: Bool {
        horizontalSizeClass == .regular
    }

    private var chromeAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.24)
    }

    private var inspectorAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.24)
    }

    private var isShowingErrorAlert: Binding<Bool> {
        Binding(
            get: { model.errorMessage != nil },
            set: { newValue in
                if !newValue {
                    model.clearError()
                }
            }
        )
    }

    private var isInspectorPresentedBinding: Binding<Bool> {
        Binding(
            get: { isRegularLayout && isInspectorPresented },
            set: { newValue in
                if isRegularLayout {
                    isInspectorPresented = newValue
                }
            }
        )
    }

    var body: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()

            if !model.filteredItems.isEmpty {
                GalleryViewerPagingView(
                    items: model.filteredItems,
                    structureVersion: model.gridStructureVersion,
                    navigationVersion: keyboardNavigationVersion,
                    imageFiles: model.imageFiles,
                    sessionState: sessionState,
                    onSingleTap: toggleChrome,
                    onSwipeUp: showCurrentItemMetadata
                )
                .ignoresSafeArea()
            }
        }
        .background {
            if !hasBlockingChildModal {
                keyboardShortcutsLayer
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .toolbarBackgroundVisibility(.hidden, for: .navigationBar, .bottomBar)
        .scrollEdgeEffectHidden(true, for: .all)
        .overlay(alignment: .bottom) {
            ZStack(alignment: .bottom) {
                GalleryViewerBottomChromeOverlay(
                    model: model,
                    sessionState: sessionState,
                    isChromeVisible: isChromeVisible,
                    isMetadataActive: isRegularLayout && isInspectorPresented,
                    reduceMotion: reduceMotion,
                    onEditTags: { id in
                        activeTagEditorID = id
                    },
                    onShowMetadata: { record in
                        handleMetadataButtonTap(for: record)
                    },
                    onApplySameStyle: { record in
                        dismissAndRun { onApplySameStyle(record) }
                    },
                    onConfirmDelete: deleteCurrentItem
                )

                if let pendingDeletion = model.pendingDeletion {
                    UndoToastBanner(
                        message: pendingDeletion.bannerMessage,
                        undoAccessibilityIdentifier: AccessibilityID.Gallery.undoDeleteButton,
                        onUndo: undoDeletionInViewer,
                        onDismiss: {
                            withAnimation(chromeAnimation) {
                                model.commitPendingDeletion()
                            }
                        }
                    )
                    .environment(\.colorScheme, .dark)
                    // 隐藏底栏时撤销条平滑贴近底部安全区，不再悬空在已隐去的底栏上方
                    .padding(.bottom, isChromeVisible ? 68 : 14)
                }
            }
            .animation(chromeAnimation, value: isChromeVisible)
            .animation(chromeAnimation, value: model.pendingDeletion?.id)
        }
        .inspector(isPresented: isInspectorPresentedBinding) {
            GalleryViewerInspectorPanel(
                model: model,
                sessionState: sessionState,
                onApplySameStyle: { selected in
                    dismissAndRun { onApplySameStyle(selected) }
                },
                onReplicateStyle: onReplicateStyle.map { handler in
                    { selected, includeArtistTags in
                        dismissAndRun { handler(selected, includeArtistTags) }
                    }
                },
                onFilterByRecipe: { recipe in
                    withAnimation(inspectorAnimation) {
                        isInspectorPresented = false
                    }
                    dismissAndRun {
                        model.selectRecipeFilter(recipe)
                    }
                },
                onEditTags: { recordID in
                    activeTagEditorID = recordID
                },
                onRemoveTag: { recordID, tag in
                    model.removeBatchTag(tag, from: [recordID])
                },
                onClose: {
                    withAnimation(inspectorAnimation) {
                        isInspectorPresented = false
                    }
                }
            )
            .inspectorColumnWidth(min: 320, ideal: 340, max: 380)
            .environment(\.colorScheme, .dark)
        }
        .onAppear {
            if sessionState.currentRecordID == nil {
                let firstID = model.filteredItems.first?.id
                sessionState.zoomTargetRecordID = firstID
                sessionState.currentRecordID = firstID
            }
        }
        .onChange(of: horizontalSizeClass) { _, newSizeClass in
            if newSizeClass == .regular, activeMetadataRecord != nil {
                activeMetadataRecord = nil
                isInspectorPresented = true
            } else if newSizeClass != .regular, isInspectorPresented {
                isInspectorPresented = false
            }
        }
        .onChange(of: model.gridStructureVersion) { _, _ in
            reconcileActiveRecordAfterStructureChange()
        }
        .onChange(of: sessionState.requestedMetadataRecordID) { _, requestedID in
            guard let requestedID else { return }
            sessionState.requestedMetadataRecordID = nil
            if isRegularLayout {
                withAnimation(inspectorAnimation) {
                    isInspectorPresented = true
                }
            } else if let record = model.record(for: requestedID) {
                activeMetadataRecord = record
            }
        }
        .onChange(of: sessionState.requestedTagEditorRecordID) { _, requestedID in
            guard let requestedID else { return }
            sessionState.requestedTagEditorRecordID = nil
            activeTagEditorID = requestedID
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
                        dismissAndRun { onApplySameStyle(selected) }
                    }
                    activeMetadataRecord = nil
                },
                onReplicateStyle: onReplicateStyle.map { handler in
                    { selected, includeArtistTags in
                        pendingAfterMetadataDismiss = {
                            dismissAndRun { handler(selected, includeArtistTags) }
                        }
                        activeMetadataRecord = nil
                    }
                },
                onFilterByRecipe: { recipe in
                    pendingAfterMetadataDismiss = {
                        dismissAndRun {
                            model.selectRecipeFilter(recipe)
                        }
                    }
                    activeMetadataRecord = nil
                },
                onEditTags: {
                    let recordID = liveRecord.id
                    pendingAfterMetadataDismiss = {
                        activeTagEditorID = recordID
                    }
                    activeMetadataRecord = nil
                },
                onRemoveTag: { tag in
                    model.removeBatchTag(tag, from: [liveRecord.id])
                }
            )
        }
        .sheet(
            isPresented: Binding(
                get: { activeTagEditorID != nil },
                set: { presented in
                    if !presented {
                        activeTagEditorID = nil
                    }
                }
            )
        ) {
            if let targetID = activeTagEditorID {
                GalleryTagEditorSheet(model: model, targetIDs: [targetID])
            }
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
        .onDisappear {
            deferredModalTask?.cancel()
            deferredModalTask = nil
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: deleteFeedbackCount)
    }

    private func reconcileActiveRecordAfterStructureChange() {
        let items = model.filteredItems
        if items.isEmpty {
            closeViewer()
            return
        }
        if let active = sessionState.currentRecordID,
            model.record(for: active) == nil
                || !items.contains(where: { $0.id == active })
        {
            let fallbackID = items.first?.id
            sessionState.isZoomed = false
            sessionState.zoomTargetRecordID = fallbackID
            sessionState.currentRecordID = fallbackID
        }
    }

    private func toggleChrome() {
        let nextVisible = !isChromeVisible
        withAnimation(chromeAnimation) {
            isChromeVisible = nextVisible
        }
        onChromeVisibilityChanged(nextVisible, !reduceMotion)
    }

    private func handleMetadataButtonTap(for record: GalleryRecord) {
        if isRegularLayout {
            withAnimation(inspectorAnimation) {
                isInspectorPresented.toggle()
            }
        } else {
            activeMetadataRecord = record
        }
    }

    private func showCurrentItemMetadata() {
        guard activeTagEditorID == nil else { return }
        if isRegularLayout {
            guard !isInspectorPresented else { return }
            withAnimation(inspectorAnimation) {
                isInspectorPresented = true
            }
            return
        }
        guard activeMetadataRecord == nil else { return }
        let targetID = sessionState.currentRecordID ?? sessionState.zoomTargetRecordID
        if let targetID, let record = model.record(for: targetID) {
            activeMetadataRecord = record
        } else if let fallbackID = model.filteredItems.first?.id,
            let record = model.record(for: fallbackID)
        {
            activeMetadataRecord = record
        }
    }

    private var hasBlockingChildModal: Bool {
        activeMetadataRecord != nil || activeTagEditorID != nil || model.errorMessage != nil
    }

    private var keyboardShortcutsLayer: some View {
        ZStack {
            Button("上一张") {
                stepViewerPage(by: -1)
            }
            .keyboardShortcut(.leftArrow, modifiers: [])

            Button("下一张") {
                stepViewerPage(by: 1)
            }
            .keyboardShortcut(.rightArrow, modifiers: [])

            Button("关闭预览", action: closeViewer)
                .keyboardShortcut(.cancelAction)
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func stepViewerPage(by delta: Int) {
        let items = model.filteredItems
        guard items.count > 1 else { return }
        let activeID = sessionState.currentRecordID ?? sessionState.zoomTargetRecordID
        let currentIndex = activeID.flatMap { id in items.firstIndex(where: { $0.id == id }) } ?? 0
        let targetIndex = currentIndex + delta
        guard items.indices.contains(targetIndex) else { return }
        let targetID = items[targetIndex].id
        sessionState.isZoomed = false
        sessionState.zoomTargetRecordID = targetID
        sessionState.currentRecordID = targetID
        keyboardNavigationVersion &+= 1
    }

    private func closeViewer() {
        onDismiss(nil)
    }

    private func dismissAndRun(_ action: @escaping () -> Void) {
        onDismiss(action)
    }

    private func deleteCurrentItem(_ item: GalleryItem) {
        deleteFeedbackCount += 1
        let items = model.filteredItems
        let currentIdx = items.firstIndex(where: { $0.id == item.id })
        let remaining = items.filter { $0.id != item.id }
        if remaining.isEmpty {
            // 先完成 zoom 缩放退出动画，再于退场完成后带动画删除最后一张，防止转场源视图丢失并消除空态瞬跳
            let deleteAnimation: Animation =
                reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.28, extraBounce: 0)
            dismissAndRun {
                withAnimation(deleteAnimation) {
                    model.deleteRecordsWithUndo(ids: [item.id])
                }
            }
        } else {
            let nextID: UUID
            if let currentIdx {
                nextID = remaining[min(currentIdx, remaining.count - 1)].id
            } else {
                nextID = remaining[0].id
            }
            sessionState.isZoomed = false
            sessionState.zoomTargetRecordID = nextID
            sessionState.currentRecordID = nextID
            model.deleteRecordsWithUndo(ids: [item.id])
        }
    }

    private func undoDeletionInViewer() {
        withAnimation(chromeAnimation) {
            if let restoredID = model.undoPendingDeletion() {
                sessionState.isZoomed = false
                sessionState.zoomTargetRecordID = restoredID
                sessionState.currentRecordID = restoredID
            }
        }
    }
}

/// 隔离订阅 `sessionState.currentRecordID` 与当前作品的底栏层，
/// 使停稳切页只重算底部操作条，绝不触发外层 `GalleryViewerPagingView` 刷新。
private struct GalleryViewerBottomChromeOverlay: View {
    let model: GalleryModel
    let sessionState: GalleryViewerSessionState
    let isChromeVisible: Bool
    let isMetadataActive: Bool
    let reduceMotion: Bool
    let onEditTags: (UUID) -> Void
    let onShowMetadata: (GalleryRecord) -> Void
    let onApplySameStyle: (GalleryRecord) -> Void
    let onConfirmDelete: (GalleryItem) -> Void

    private var currentItem: GalleryItem? {
        _ = model.gridContentMutationVersion
        if let currentID = sessionState.currentRecordID,
            let record = model.record(for: currentID)
        {
            return GalleryItem(record: record)
        }
        return model.filteredItems.first
    }

    var body: some View {
        if let item = currentItem {
            GalleryViewerBottomBarView(
                item: item,
                shareItem: model.shareItem(for: item),
                isSavingPhoto: model.isSavingPhotos,
                isMetadataActive: isMetadataActive,
                onToggleFavorite: {
                    model.toggleFavorite(id: item.id)
                },
                onSaveToPhotos: {
                    Task {
                        await model.saveRecordsToPhotos(ids: [item.id])
                    }
                },
                onEditTags: {
                    onEditTags(item.id)
                },
                onRemoveTag: { tag in
                    model.removeBatchTag(tag, from: [item.id])
                },
                onShowMetadata: {
                    if let record = model.record(for: item.id) {
                        onShowMetadata(record)
                    }
                },
                onApplySameStyle: {
                    if let record = model.record(for: item.id) {
                        onApplySameStyle(record)
                    }
                },
                onConfirmDelete: {
                    onConfirmDelete(item)
                }
            )
            .opacity(isChromeVisible ? 1 : 0)
            .offset(y: (isChromeVisible || reduceMotion) ? 0 : 12)
            .allowsHitTesting(isChromeVisible)
            .accessibilityHidden(!isChromeVisible)
        }
    }
}

/// 隔离订阅 `sessionState.currentRecordID` 的 Regular 右侧「生成信息」检查器，
/// 直接整包嵌入 `GalleryMetadataSheet(.embedded)`，滑动切页实时同步且不触发分页容器刷新。
private struct GalleryViewerInspectorPanel: View {
    let model: GalleryModel
    let sessionState: GalleryViewerSessionState
    let onApplySameStyle: (GalleryRecord) -> Void
    var onReplicateStyle: ((GalleryRecord, Bool) -> Void)? = nil
    var onFilterByRecipe: ((GalleryRecipeFilter) -> Void)? = nil
    let onEditTags: (UUID) -> Void
    let onRemoveTag: (UUID, String) -> Void
    let onClose: () -> Void

    private var currentRecord: GalleryRecord? {
        _ = model.gridContentMutationVersion
        if let currentID = sessionState.currentRecordID,
            let record = model.record(for: currentID)
        {
            return record
        }
        if let firstID = model.filteredItems.first?.id {
            return model.record(for: firstID)
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            if let record = currentRecord {
                let snapshot = model.decodedSnapshot(for: record)
                GalleryMetadataSheet(
                    record: record,
                    snapshot: snapshot,
                    presentationMode: .embedded,
                    recipeAttribution: model.effectiveRecipeAttribution(for: record, snapshot: snapshot),
                    onApplySameStyle: onApplySameStyle,
                    onReplicateStyle: onReplicateStyle,
                    onFilterByRecipe: onFilterByRecipe,
                    onEditTags: {
                        onEditTags(record.id)
                    },
                    onRemoveTag: { tag in
                        onRemoveTag(record.id, tag)
                    },
                    onClose: onClose
                )
            } else {
                Color(.secondarySystemBackground).ignoresSafeArea()
            }
        }
    }
}

#if DEBUG
    #Preview {
        let app = AppModel(dependencies: .preview())
        GalleryViewerView(
            model: app.gallery,
            sessionState: GalleryViewerSessionState(),
            onApplySameStyle: app.applySameStyleFromGallery,
            onDismiss: { _ in }
        )
    }
#endif
