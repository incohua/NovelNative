import NovelCore
import SwiftUI

/// 生成页全屏放大预览：采用原生 UIKit `GeneratedImagePagingView`（16pt 页缝 + `ZoomableScrollContainerView` + `isZoomed` 联动）
/// 与 UIKit `UIViewController.Transition.zoom` 宿主，与图库大图保持 100% 一致的跟手缩放、翻页与退场体验。
struct GenerateImageLightboxView: View {
    private struct MetadataSheetPayload: Identifiable {
        let id = UUID()
        let record: GalleryRecord
        let snapshot: GalleryGenerationSnapshot
    }

    private struct MatchTaskKey: Equatable {
        let selectedIndex: Int
        let availableCount: Int
        let selectedRecordID: UUID?
        let selectedSeed: Int?
        let selectedByteCount: Int
        let galleryStructureVersion: UInt64
        let galleryRecordCount: Int
    }

    @Bindable var model: GenerateModel
    var gallery: GalleryModel?
    var lightboxBridge: GenerateLightboxSessionBridge? = nil
    var onSaveStylePreset: ((GalleryRecord) -> Void)?
    var onImg2Prompt: ((Data) -> Void)?
    var onLocalUpscale: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var isChromeVisible = true
    @State private var cachedMatchKey: MatchTaskKey?
    @State private var cachedMatchedRecordID: UUID?
    @State private var cachedResolvedSnapshot: GalleryGenerationSnapshot?
    @State private var cachedFallbackKey: MatchTaskKey?
    @State private var cachedFallbackPair: (record: GalleryRecord, snapshot: GalleryGenerationSnapshot)?
    @State private var legacyMatchTask: Task<Void, Never>?
    @State private var activeMetadataPayload: MetadataSheetPayload?
    @State private var activeTagEditorID: UUID?
    @State private var pendingAfterMetadataDismiss: (() -> Void)?
    @State private var deferredMetadataModalTask: Task<Void, Never>?
    @State private var deleteFeedbackCount = 0
    @AccessibilityFocusState private var isCloseButtonFocused: Bool

    private var chromeAnimation: Animation {
        AppMotion.chrome(reduceMotion: reduceMotion)
    }

    private var isShowingActionAlert: Binding<Bool> {
        Binding(
            get: { model.actionAlertMessage != nil },
            set: { isPresented in
                if !isPresented {
                    model.dismissActionAlert()
                }
            }
        )
    }

    private var currentMatchKey: MatchTaskKey? {
        let images = model.phase.availableImages
        guard !images.isEmpty else { return nil }
        let safeIndex = min(max(model.phase.selectedPageIndex, 0), images.count - 1)
        let current = images[safeIndex]
        return MatchTaskKey(
            selectedIndex: safeIndex,
            availableCount: images.count,
            selectedRecordID: current.galleryRecordID,
            selectedSeed: current.seed,
            selectedByteCount: current.data.count,
            galleryStructureVersion: gallery?.gridStructureVersion ?? 0,
            galleryRecordCount: gallery?.records.count ?? 0
        )
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black
                    .ignoresSafeArea()

                let images = model.phase.availableImages
                if !images.isEmpty {
                    let safeIndex = min(max(model.phase.selectedPageIndex, 0), images.count - 1)
                    imagePager(images: images, safeIndex: safeIndex)
                }
            }
            .background {
                if !hasBlockingChildModal {
                    keyboardShortcutsLayer
                }
            }
            .overlay(alignment: .bottom) {
                bottomOverlayStack
                    .animation(chromeAnimation, value: isChromeVisible)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                toolbarContent
            }
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackgroundVisibility(.hidden, for: .navigationBar, .bottomBar)
            .toolbarVisibility(isChromeVisible ? .visible : .hidden, for: .navigationBar)
            .statusBarHidden(!isChromeVisible)
            .scrollEdgeEffectHidden(true, for: .all)
            .animation(chromeAnimation, value: isChromeVisible)
            .onAppear {
                isCloseButtonFocused = true
                refreshMatchedRecord()
                syncBridgeSlotKey()
            }
            .onDisappear {
                legacyMatchTask?.cancel()
                legacyMatchTask = nil
                deferredMetadataModalTask?.cancel()
                deferredMetadataModalTask = nil
                lightboxBridge?.isZoomed = false
            }
            .onChange(of: currentMatchKey) { _, _ in
                refreshMatchedRecord()
                syncBridgeSlotKey()
            }
            .onChange(of: isChromeVisible) { _, visible in
                lightboxBridge?.onChromeVisibilityChanged?(visible, !reduceMotion)
            }
            .sheet(
                item: $activeMetadataPayload,
                onDismiss: performPendingAfterMetadataDismiss
            ) { payload in
                let liveRecord = gallery?.record(for: payload.record.id) ?? payload.record
                let isBackedByGallery = gallery?.record(for: payload.record.id) != nil
                let recipeAttribution: GalleryRecipeFilter? =
                    if let gallery {
                        gallery.effectiveRecipeAttribution(for: liveRecord, snapshot: payload.snapshot)
                    } else if let presetID = liveRecord.stylePresetID ?? payload.snapshot.stylePresetID,
                        let presetName = (liveRecord.stylePresetName ?? payload.snapshot.stylePresetName)?
                            .trimmingCharacters(in: .whitespacesAndNewlines),
                        !presetName.isEmpty
                    {
                        GalleryRecipeFilter(id: presetID, name: presetName)
                    } else {
                        nil
                    }
                GalleryMetadataSheet(
                    record: liveRecord,
                    snapshot: payload.snapshot,
                    recipeAttribution: recipeAttribution,
                    onApplySameStyle: { _ in
                        pendingAfterMetadataDismiss = {
                            applySameStyleAndClose(snapshot: payload.snapshot)
                        }
                        activeMetadataPayload = nil
                    },
                    onEditTags: isBackedByGallery
                        ? {
                            let recordID = liveRecord.id
                            pendingAfterMetadataDismiss = {
                                activeTagEditorID = recordID
                            }
                            activeMetadataPayload = nil
                        }
                        : nil,
                    onRemoveTag: isBackedByGallery
                        ? { tag in
                            gallery?.removeBatchTag(tag, from: [liveRecord.id])
                        }
                        : nil
                )
            }
            .sheet(
                isPresented: Binding(
                    get: { activeTagEditorID != nil && gallery != nil },
                    set: { isPresented in
                        if !isPresented {
                            activeTagEditorID = nil
                        }
                    }
                )
            ) {
                if let gallery, let targetID = activeTagEditorID {
                    GalleryTagEditorSheet(model: gallery, targetIDs: [targetID])
                }
            }
            .alert("提示", isPresented: isShowingActionAlert) {
                Button("好", role: .cancel) {
                    model.dismissActionAlert()
                }
            } message: {
                if let message = model.actionAlertMessage {
                    Text(message)
                }
            }
            .sensoryFeedback(.impact(weight: .medium), trigger: deleteFeedbackCount)
        }
    }

    private var activeUndoBannerMessage: String? {
        if let pendingDeletion = gallery?.pendingDeletion {
            return pendingDeletion.bannerMessage
        }
        if model.pendingStageImageDeletion != nil {
            return String(localized: "已删除 1 张作品")
        }
        return nil
    }

    @ViewBuilder
    private var bottomOverlayStack: some View {
        let images = model.phase.availableImages
        if !images.isEmpty {
            let safeIndex = min(max(model.phase.selectedPageIndex, 0), images.count - 1)
            let current = images[safeIndex]
            let matchedRecord = currentMatchedRecord()
            let resolved = resolvedRecordAndSnapshot(
                for: current,
                at: safeIndex,
                matchedRecord: matchedRecord
            )
            let shareItem = GeneratedImageShareItem(
                image: current,
                fallbackFormat: model.params.outputFormat
            )

            VStack(spacing: 10) {
                // 撤销横幅独立于 Chrome 显隐：点击画面隐藏底栏时不隐藏或禁点撤销条，且平滑下移贴近安全区
                if let bannerMessage = activeUndoBannerMessage {
                    UndoToastBanner(
                        message: bannerMessage,
                        undoAccessibilityIdentifier: AccessibilityID.Gallery.undoDeleteButton,
                        onUndo: undoLightboxImageDeletion,
                        onDismiss: {
                            model.dismissPendingStageImageDeletion(gallery: gallery)
                        }
                    )
                    .environment(\.colorScheme, .dark)
                    .padding(.bottom, isChromeVisible ? 0 : 12)
                }

                if isChromeVisible {
                    GalleryViewerBottomBarView(
                        item: GalleryItem(record: resolved.record),
                        shareItem: shareItem,
                        isSavingPhoto: model.isSavingPhoto,
                        canEditGalleryMetadata: gallery != nil && matchedRecord != nil,
                        onToggleFavorite: {
                            if let gallery, let matchedRecord {
                                gallery.toggleFavorite(id: matchedRecord.id)
                            }
                        },
                        onSaveToPhotos: triggerSaveToPhotos,
                        onEditTags: {
                            if gallery != nil, let matchedRecord {
                                activeTagEditorID = matchedRecord.id
                            }
                        },
                        onRemoveTag: { tag in
                            if let gallery, let matchedRecord {
                                gallery.removeBatchTag(tag, from: [matchedRecord.id])
                            }
                        },
                        onShowMetadata: {
                            activeMetadataPayload = MetadataSheetPayload(
                                record: resolved.record,
                                snapshot: resolved.snapshot
                            )
                        },
                        onApplySameStyle: {
                            applySameStyleAndClose(snapshot: resolved.snapshot)
                        },
                        onConfirmDelete: {
                            deleteCurrentImage(at: safeIndex, matchedRecord: matchedRecord)
                        }
                    )
                    .transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : 12)))
                }
            }
        }
    }

    private func imagePager(images: [GeneratedImage], safeIndex: Int) -> some View {
        GeneratedImagePagingView(
            images: images,
            selectedIndex: safeIndex,
            maxPixelSize: GalleryImagePipeline.defaultFullImageMaxPixelSize,
            onSelectIndex: { newIndex in
                if images.indices.contains(newIndex), newIndex != model.phase.selectedPageIndex {
                    model.selectCompletedImage(at: newIndex)
                    syncBridgeSlotKey()
                }
            },
            onSingleTap: toggleChrome,
            onSwipeUp: presentCurrentMetadataSheet,
            onZoomStateChanged: { isZoomed in
                lightboxBridge?.isZoomed = isZoomed
            },
            onRegisterImageFrameProvider: { provider in
                lightboxBridge?.currentImageFrameInView = provider
            }
        )
        .ignoresSafeArea()
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("关闭预览", systemImage: AppSymbols.close, action: closeLightbox)
                .accessibilityFocused($isCloseButtonFocused)
        }

        let images = model.phase.availableImages
        if !images.isEmpty {
            let safeIndex = min(max(model.phase.selectedPageIndex, 0), images.count - 1)
            let current = images[safeIndex]

            if images.count > 1 {
                ToolbarItem(placement: .principal) {
                    Text("\((safeIndex + 1).formatted()) / \(images.count.formatted())")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                        .animation(AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.2), value: safeIndex)
                }
            }

            ToolbarItem(placement: .topBarTrailing) {
                let matchedRecord = currentMatchedRecord()
                Menu("更多操作", systemImage: AppSymbols.more) {
                    GenerateArtworkMenuContent(
                        model: model,
                        onOpenEnhance: openEnhanceFromLightbox,
                        onOpenInpaint: openInpaintFromLightbox,
                        onOpenSketchCanvas: openSketchCanvasFromLightbox,
                        onGenerateVariations: generateVariationsFromLightbox,
                        onOpenRefine: openRefineFromLightbox,
                        onLocalUpscale: onLocalUpscale.map { _ in
                            {
                                requestLocalUpscaleFromLightbox()
                            }
                        },
                        onSaveStylePreset: onSaveStylePreset.map { _ in
                            {
                                let resolved = resolvedRecordAndSnapshot(
                                    for: current,
                                    at: safeIndex,
                                    matchedRecord: matchedRecord
                                )
                                requestSaveStylePreset(for: resolved.record)
                            }
                        },
                        onImg2Prompt: onImg2Prompt.map { _ in
                            {
                                requestImg2Prompt(for: current.data)
                            }
                        },
                        onEditTags: (gallery != nil && matchedRecord != nil)
                            ? {
                                if let matchedRecord {
                                    activeTagEditorID = matchedRecord.id
                                }
                            } : nil,
                        onShowMetadata: presentCurrentMetadataSheet
                    )
                }
                .menuOrder(.fixed)
            }
        }
    }

    private func syncBridgeSlotKey() {
        let isComparisonSideBySide: Bool =
            if case .completedComparison = model.phase, model.comparisonDisplayMode == .sideBySide {
                true
            } else {
                false
            }
        let selectedIdx = model.phase.selectedPageIndex
        lightboxBridge?.currentSlotKey = {
            if isComparisonSideBySide {
                return GenerateLightboxTransitionRegistry.comparisonSlotKey(for: selectedIdx)
            }
            return GenerateLightboxTransitionRegistry.singleStageKey
        }
    }

    private func currentMatchedRecord() -> GalleryRecord? {
        guard let gallery else { return nil }
        _ = gallery.gridContentMutationVersion
        guard cachedMatchKey == currentMatchKey, let cachedMatchedRecordID else {
            return nil
        }
        return gallery.record(for: cachedMatchedRecordID)
    }

    private func refreshMatchedRecord() {
        legacyMatchTask?.cancel()
        legacyMatchTask = nil

        let key = currentMatchKey
        let images = model.phase.availableImages
        guard let key, !images.isEmpty else {
            cachedMatchKey = key
            cachedMatchedRecordID = nil
            cachedResolvedSnapshot = nil
            cachedFallbackKey = nil
            cachedFallbackPair = nil
            return
        }

        let safeIndex = min(max(model.phase.selectedPageIndex, 0), images.count - 1)
        let currentImage = images[safeIndex]
        cachedMatchKey = key

        // 优先走 O(1) 稳定 ID 精确匹配；未命中且无 ID 的历史外部图转入后台线程比对原图字节，杜绝主线程同步读盘
        if let gallery {
            if let recordID = currentImage.galleryRecordID {
                if let matched = gallery.record(for: recordID) {
                    cachedMatchedRecordID = matched.id
                    cachedResolvedSnapshot = gallery.decodedSnapshot(for: matched)
                    cachedFallbackKey = nil
                    cachedFallbackPair = nil
                    return
                }
                cachedMatchedRecordID = nil
                cachedResolvedSnapshot = nil
                updateCachedFallbackIfNeeded(for: currentImage, at: safeIndex, key: key)
                return
            }

            // 历史/外部图无 galleryRecordID：先预建兜底快照，后台读盘校验最近 24 条
            cachedMatchedRecordID = nil
            cachedResolvedSnapshot = nil
            updateCachedFallbackIfNeeded(for: currentImage, at: safeIndex, key: key)

            let candidates = Array(gallery.records.prefix(24))
            if let diskStore = gallery.imageFiles as? ApplicationSupportImageFileStore, !candidates.isEmpty {
                let candidateRefs: [(id: UUID, fileName: String, formatRawValue: String, seed: UInt32?)] =
                    candidates.map { rec in
                        (rec.id, rec.fileName, rec.formatRawValue, gallery.decodedSnapshot(for: rec).seed)
                    }
                let imageData = currentImage.data
                let expectedFormatRaw = currentImage.format?.rawValue
                let expectedSeed = currentImage.seed.flatMap { UInt32(exactly: $0) }
                legacyMatchTask = Task {
                    let matchedID = await Self.matchLegacyCandidateOnDisk(
                        imageData: imageData,
                        expectedFormatRaw: expectedFormatRaw,
                        expectedSeed: expectedSeed,
                        candidates: candidateRefs,
                        store: diskStore
                    )
                    guard !Task.isCancelled, cachedMatchKey == key, let matchedID,
                        let liveRecord = gallery.record(for: matchedID)
                    else {
                        return
                    }
                    cachedMatchedRecordID = liveRecord.id
                    cachedResolvedSnapshot = gallery.decodedSnapshot(for: liveRecord)
                }
                return
            }

            if let matched = Self.matchGalleryRecord(for: currentImage, in: gallery) {
                cachedMatchedRecordID = matched.id
                cachedResolvedSnapshot = gallery.decodedSnapshot(for: matched)
                cachedFallbackKey = nil
                cachedFallbackPair = nil
                return
            }
        }

        updateCachedFallbackIfNeeded(for: currentImage, at: safeIndex, key: key)
    }

    private func updateCachedFallbackIfNeeded(
        for image: GeneratedImage,
        at index: Int,
        key: MatchTaskKey
    ) {
        if cachedFallbackKey == key, cachedFallbackPair != nil {
            return
        }
        cachedFallbackKey = key
        cachedFallbackPair = Self.makeFallbackRecordAndSnapshot(for: image, at: index, model: model)
    }

    private func resolvedRecordAndSnapshot(
        for image: GeneratedImage,
        at index: Int,
        matchedRecord: GalleryRecord?
    ) -> (record: GalleryRecord, snapshot: GalleryGenerationSnapshot) {
        if let gallery, let matchedRecord {
            let snapshot: GalleryGenerationSnapshot =
                if cachedMatchedRecordID == matchedRecord.id, let cachedResolvedSnapshot {
                    cachedResolvedSnapshot
                } else {
                    gallery.decodedSnapshot(for: matchedRecord)
                }
            return (matchedRecord, snapshot)
        }
        if let key = currentMatchKey, cachedFallbackKey == key, let cachedFallbackPair {
            return cachedFallbackPair
        }
        return Self.makeFallbackRecordAndSnapshot(for: image, at: index, model: model)
    }

    private func toggleChrome() {
        withAnimation(chromeAnimation) {
            isChromeVisible.toggle()
        }
    }

    private func presentCurrentMetadataSheet() {
        guard activeMetadataPayload == nil, activeTagEditorID == nil else { return }
        let images = model.phase.availableImages
        guard !images.isEmpty else { return }
        let safeIndex = min(max(model.phase.selectedPageIndex, 0), images.count - 1)
        let current = images[safeIndex]
        let matchedRecord = currentMatchedRecord()
        let resolved = resolvedRecordAndSnapshot(
            for: current,
            at: safeIndex,
            matchedRecord: matchedRecord
        )
        activeMetadataPayload = MetadataSheetPayload(
            record: resolved.record,
            snapshot: resolved.snapshot
        )
    }

    private var hasBlockingChildModal: Bool {
        activeMetadataPayload != nil || activeTagEditorID != nil || model.actionAlertMessage != nil
    }

    private var keyboardShortcutsLayer: some View {
        ZStack {
            Button("上一张") {
                stepLightboxImage(by: -1)
            }
            .keyboardShortcut(.leftArrow, modifiers: [])

            Button("下一张") {
                stepLightboxImage(by: 1)
            }
            .keyboardShortcut(.rightArrow, modifiers: [])

            Button("关闭预览", action: closeLightbox)
                .keyboardShortcut(.cancelAction)
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func stepLightboxImage(by delta: Int) {
        let images = model.phase.availableImages
        guard images.count > 1 else { return }
        let safeIndex = min(max(model.phase.selectedPageIndex, 0), images.count - 1)
        let targetIndex = safeIndex + delta
        guard images.indices.contains(targetIndex) else { return }
        lightboxBridge?.isZoomed = false
        model.selectCompletedImage(at: targetIndex)
        syncBridgeSlotKey()
    }

    private func closeLightbox() {
        model.isLightboxPresented = false
        dismiss()
    }

    private func triggerSaveToPhotos() {
        Task {
            await model.saveSelectedImageToPhotos()
        }
    }

    private func openRefineFromLightbox() {
        model.requestPostLightboxAction(.openRefine)
        dismiss()
    }

    private func openEnhanceFromLightbox() {
        model.requestPostLightboxAction(.openEnhance)
        dismiss()
    }

    private func generateVariationsFromLightbox() {
        model.requestPostLightboxAction(.generateVariations)
        dismiss()
    }

    private func openInpaintFromLightbox() {
        model.requestPostLightboxAction(.openInpaint)
        dismiss()
    }

    private func openSketchCanvasFromLightbox() {
        model.requestPostLightboxAction(.openSketchCanvas)
        dismiss()
    }

    private func requestSaveStylePreset(for record: GalleryRecord) {
        onSaveStylePreset?(record)
        closeLightbox()
    }

    private func requestImg2Prompt(for imageData: Data) {
        onImg2Prompt?(imageData)
        closeLightbox()
    }

    private func requestLocalUpscaleFromLightbox() {
        onLocalUpscale?()
        closeLightbox()
    }

    private func applySameStyleAndClose(snapshot: GalleryGenerationSnapshot) {
        model.applyGallerySnapshot(snapshot)
        closeLightbox()
    }

    private func performPendingAfterMetadataDismiss() {
        guard let action = pendingAfterMetadataDismiss else { return }
        pendingAfterMetadataDismiss = nil
        deferredMetadataModalTask?.cancel()
        deferredMetadataModalTask = ModalPresentationCoordinator.scheduleAfterDismissal {
            action()
            deferredMetadataModalTask = nil
        }
    }

    private func deleteCurrentImage(at index: Int, matchedRecord: GalleryRecord?) {
        deleteFeedbackCount += 1
        let available = model.phase.availableImages
        guard available.indices.contains(index) else { return }
        let targetImage = available[index]
        let hadGalleryRecord = gallery != nil && matchedRecord != nil

        if let gallery, let matchedRecord {
            gallery.deleteRecordsWithUndo(ids: [matchedRecord.id])
        } else if let gallery, let pendingID = targetImage.galleryRecordID {
            // 图库异步落盘尚未完成时取消待入库 ID，防止删除后在图库“复活”
            gallery.cancelPendingIngest(recordID: pendingID)
        }

        model.recordStageImageDeletion(
            image: targetImage,
            index: index,
            hadGalleryRecord: hadGalleryRecord
        )
        cachedMatchKey = nil
        cachedMatchedRecordID = nil
        cachedResolvedSnapshot = nil
        cachedFallbackKey = nil
        cachedFallbackPair = nil
        model.removeCompletedImage(at: index)
        if model.phase.availableImages.isEmpty {
            closeLightbox()
        }
    }

    private func undoLightboxImageDeletion() {
        _ = model.undoPendingStageImageDeletion(gallery: gallery)
        cachedMatchKey = nil
        cachedMatchedRecordID = nil
        cachedResolvedSnapshot = nil
        cachedFallbackKey = nil
        cachedFallbackPair = nil
    }

    @concurrent
    private nonisolated static func matchLegacyCandidateOnDisk(
        imageData: Data,
        expectedFormatRaw: String?,
        expectedSeed: UInt32?,
        candidates: [(id: UUID, fileName: String, formatRawValue: String, seed: UInt32?)],
        store: ApplicationSupportImageFileStore
    ) async -> UUID? {
        guard !imageData.isEmpty else { return nil }
        let searchPool: [(id: UUID, fileName: String, formatRawValue: String, seed: UInt32?)]
        if let expectedFormatRaw {
            let matching = candidates.filter { $0.formatRawValue == expectedFormatRaw }
            searchPool = matching.isEmpty ? candidates : matching
        } else {
            searchPool = candidates
        }

        func firstExact(in pool: [(id: UUID, fileName: String, formatRawValue: String, seed: UInt32?)]) -> UUID? {
            for candidate in pool {
                if Task.isCancelled { return nil }
                if let url = store.imageFileURL(fileName: candidate.fileName),
                    let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
                    fileSize != imageData.count
                {
                    continue
                }
                if let loaded = try? store.loadImageData(fileName: candidate.fileName), loaded == imageData {
                    return candidate.id
                }
            }
            return nil
        }

        if let expectedSeed {
            let seedMatches = searchPool.filter { $0.seed == expectedSeed }
            if let hit = firstExact(in: seedMatches) {
                return hit
            }
        }
        return firstExact(in: searchPool)
    }

    /// 优先按成图绑定的稳定 `galleryRecordID` 精确查找；若该 ID 非空但图库已无此记录，立即返回 `nil` 绝不退化误匹配。
    /// 仅当历史/外部成图未携带 `galleryRecordID` 时，才在最近 24 条内按 seed 候选与原图字节严格比对。
    static func matchGalleryRecord(
        for image: GeneratedImage,
        in gallery: GalleryModel
    ) -> GalleryRecord? {
        if let recordID = image.galleryRecordID {
            return gallery.record(for: recordID)
        }

        let candidates = gallery.records.prefix(24)
        guard !candidates.isEmpty else { return nil }

        let searchPool: [GalleryRecord]
        if let expectedFormatRaw = image.format?.rawValue {
            let matchingFormat = candidates.filter { $0.formatRawValue == expectedFormatRaw }
            searchPool = matchingFormat.isEmpty ? Array(candidates) : matchingFormat
        } else {
            searchPool = Array(candidates)
        }

        if let rawSeed = image.seed, let expectedSeed = UInt32(exactly: rawSeed) {
            let seedMatches = searchPool.filter { record in
                gallery.decodedSnapshot(for: record).seed == expectedSeed
            }
            if let exact = firstExactDataMatch(for: image.data, in: seedMatches, gallery: gallery) {
                return exact
            }
        }

        return firstExactDataMatch(for: image.data, in: searchPool, gallery: gallery)
    }

    /// 当图库未传入或成图尚未命中入库记录时，构造稳定的内存兜底记录与参数快照，确保底栏与参数页不崩溃。
    static func makeFallbackRecordAndSnapshot(
        for image: GeneratedImage,
        at index: Int,
        model: GenerateModel
    ) -> (record: GalleryRecord, snapshot: GalleryGenerationSnapshot) {
        let resolvedParams = model.resolvedParamsForGeneration()
        let snapshot = GalleryGenerationSnapshot(
            params: resolvedParams,
            actualSeed: image.seed,
            stylePresetID: model.activeStylePreset?.id,
            stylePresetName: model.activeStylePreset?.name,
            stylePresetPrompt: model.activeStylePreset?.positivePrompt
        )
        let dims: (width: Int, height: Int) =
            if model.completedImageDimensions.indices.contains(index) {
                model.completedImageDimensions[index]
            } else {
                resolvedParams.resolution.dimensions
            }
        let format = image.format ?? resolvedParams.outputFormat
        let encodedSnapshot = (try? JSONEncoder().encode(snapshot)) ?? Data()
        let record = GalleryRecord(
            id: fallbackRecordID(for: image, at: index),
            fileName: "",
            formatRawValue: format.rawValue,
            width: dims.width,
            height: dims.height,
            modelIdentifier: snapshot.model.rawIdentifier,
            prompt: resolvedParams.prompt,
            negativePrompt: resolvedParams.negativePrompt,
            isFavorite: false,
            customTags: [],
            stylePresetID: model.activeStylePreset?.id,
            stylePresetName: model.activeStylePreset?.name,
            snapshotData: encodedSnapshot
        )
        return (record, snapshot)
    }

    static func fallbackRecordID(for image: GeneratedImage, at index: Int) -> UUID {
        var bytes = [UInt8](repeating: 0, count: 16)
        let seedValue = UInt64(bitPattern: Int64(image.seed ?? -1))
        let countValue = UInt64(image.data.count)
        let indexByte = UInt8(truncatingIfNeeded: index)
        for shift in 0..<8 {
            bytes[shift] = UInt8(truncatingIfNeeded: seedValue >> (shift * 8))
            bytes[8 + shift] = UInt8(truncatingIfNeeded: countValue >> (shift * 8))
        }
        bytes[0] ^= indexByte
        bytes[6] = (bytes[6] & 0x0F) | 0x40
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(
            uuid: (
                bytes[0], bytes[1], bytes[2], bytes[3],
                bytes[4], bytes[5], bytes[6], bytes[7],
                bytes[8], bytes[9], bytes[10], bytes[11],
                bytes[12], bytes[13], bytes[14], bytes[15]
            )
        )
    }

    private static func firstExactDataMatch(
        for imageData: Data,
        in records: [GalleryRecord],
        gallery: GalleryModel
    ) -> GalleryRecord? {
        guard !imageData.isEmpty else { return nil }
        for record in records {
            if let url = gallery.imageFiles.imageFileURL(fileName: record.fileName) {
                let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
                if let fileSize, fileSize != imageData.count {
                    continue
                }
            }
            if gallery.loadImageData(for: record) == imageData {
                return record
            }
        }
        return nil
    }
}

#if DEBUG
    #Preview {
        GenerateImageLightboxView(model: GenerateModel.preview())
    }
#endif
