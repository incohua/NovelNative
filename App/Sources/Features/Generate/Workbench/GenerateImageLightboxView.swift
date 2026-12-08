import NovelCore
import SwiftUI

/// 生成页全屏放大预览：采用原生 `NavigationStack` + `.toolbar` + 统一横向分页 `ScrollView` + `UIScrollView` 缩放，
/// 底栏直接复用图库 `GalleryViewerBottomBarView`，外层搭配 iOS 26 `.navigationTransition(.zoom)` 支持系统级任意位置下拉跟手退出。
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
    var onSaveStylePreset: ((GalleryRecord) -> Void)?
    var onImg2Prompt: ((Data) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var isChromeVisible = true
    @State private var scrolledIndex: Int?
    @State private var cachedMatchKey: MatchTaskKey?
    @State private var cachedMatchedRecordID: UUID?
    @State private var cachedResolvedSnapshot: GalleryGenerationSnapshot?
    @State private var activeMetadataPayload: MetadataSheetPayload?
    @State private var activeTagEditorID: UUID?
    @State private var pendingAfterMetadataDismiss: (() -> Void)?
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
            .overlay(alignment: .bottom) {
                bottomBarOverlay
                    .animation(chromeAnimation, value: isChromeVisible)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                toolbarContent
            }
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackgroundVisibility(.hidden, for: .navigationBar, .bottomBar)
            .toolbarVisibility(isChromeVisible ? .visible : .hidden, for: .navigationBar)
            .scrollEdgeEffectHidden(true, for: .all)
            .animation(chromeAnimation, value: isChromeVisible)
            .onAppear {
                isCloseButtonFocused = true
                refreshMatchedRecord()
            }
            .onChange(of: currentMatchKey) { _, _ in
                refreshMatchedRecord()
            }
            .sheet(
                item: $activeMetadataPayload,
                onDismiss: performPendingAfterMetadataDismiss
            ) { payload in
                let liveRecord = gallery?.record(for: payload.record.id) ?? payload.record
                let isBackedByGallery = gallery?.record(for: payload.record.id) != nil
                GalleryMetadataSheet(
                    record: liveRecord,
                    snapshot: payload.snapshot,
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

    @ViewBuilder
    private var bottomBarOverlay: some View {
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
            .opacity(isChromeVisible ? 1 : 0)
            .offset(y: (isChromeVisible || reduceMotion) ? 0 : 12)
            .allowsHitTesting(isChromeVisible)
            .accessibilityHidden(!isChromeVisible)
        }
    }

    private func imagePager(images: [GeneratedImage], safeIndex: Int) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(Array(images.indices), id: \.self) { idx in
                    ZoomableImageView(
                        data: images[idx].data,
                        maxPixelSize: GalleryImagePipeline.defaultFullImageMaxPixelSize,
                        onSingleTap: toggleChrome,
                        onSwipeUp: presentCurrentMetadataSheet
                    )
                    .containerRelativeFrame([.horizontal, .vertical])
                    .id(idx)
                }
            }
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.paging)
        .scrollDisabled(images.count <= 1)
        .scrollPosition(id: $scrolledIndex)
        .contentMargins(.zero, for: .scrollContent)
        .scrollEdgeEffectHidden(true, for: .all)
        .ignoresSafeArea()
        .onAppear {
            scrolledIndex = safeIndex
        }
        .onChange(of: safeIndex) { _, newValue in
            if scrolledIndex != newValue {
                scrolledIndex = newValue
            }
        }
        .onChange(of: images.count) { _, newCount in
            if let current = scrolledIndex, current >= newCount {
                scrolledIndex = max(0, newCount - 1)
            }
        }
        .onChange(of: scrolledIndex) { _, newValue in
            if let newValue, images.indices.contains(newValue), newValue != safeIndex {
                model.selectCompletedImage(at: newValue)
            }
        }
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

    private func currentMatchedRecord() -> GalleryRecord? {
        guard let gallery else { return nil }
        _ = gallery.gridContentMutationVersion
        guard cachedMatchKey == currentMatchKey, let cachedMatchedRecordID else {
            return nil
        }
        return gallery.record(for: cachedMatchedRecordID)
    }

    private func refreshMatchedRecord() {
        let key = currentMatchKey
        let images = model.phase.availableImages
        guard let key, let gallery, !images.isEmpty else {
            cachedMatchKey = key
            cachedMatchedRecordID = nil
            cachedResolvedSnapshot = nil
            return
        }
        let safeIndex = min(max(model.phase.selectedPageIndex, 0), images.count - 1)
        cachedMatchKey = key
        if let matched = Self.matchGalleryRecord(for: images[safeIndex], in: gallery) {
            cachedMatchedRecordID = matched.id
            cachedResolvedSnapshot = gallery.decodedSnapshot(for: matched)
        } else {
            cachedMatchedRecordID = nil
            cachedResolvedSnapshot = nil
        }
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

    private func applySameStyleAndClose(snapshot: GalleryGenerationSnapshot) {
        model.applyGallerySnapshot(snapshot)
        closeLightbox()
    }

    private func performPendingAfterMetadataDismiss() {
        guard let action = pendingAfterMetadataDismiss else { return }
        pendingAfterMetadataDismiss = nil
        action()
    }

    private func deleteCurrentImage(at index: Int, matchedRecord: GalleryRecord?) {
        deleteFeedbackCount += 1
        if let gallery, let matchedRecord {
            gallery.deleteRecords(ids: [matchedRecord.id])
        }
        cachedMatchKey = nil
        cachedMatchedRecordID = nil
        cachedResolvedSnapshot = nil
        model.removeCompletedImage(at: index)
        if model.phase.availableImages.isEmpty {
            dismiss()
        }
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
