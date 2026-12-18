import NovelCore
import SwiftUI

/// 生成页上方画布区（常驻画布容器：空态轮廓、ChatGPT 风格渐进清晰生成层、多图分页成图与画布内异常提示）。
struct GenerateStageView: View {
    private struct PhaseTransitionSignature: Equatable {
        let isIdle: Bool
        let isGenerating: Bool
        let isComparison: Bool
        let availableCount: Int
        let selectedPageIndex: Int
    }

    private enum CompletionRevealStyle: Equatable {
        /// 官方流式生图已有中间帧：延续柔焦幕布自上而下滑落收束。
        case streamedCurtain
        /// 非流式 / 第三方中转一次性出图：成图从轻微模糊与略微放大状态平滑聚焦收束。
        case softFocusSettle
    }

    @Bindable var model: GenerateModel
    var gallery: GalleryModel? = nil
    let lightboxRegistry: GenerateLightboxTransitionRegistry
    var onLocalUpscale: (() -> Void)? = nil
    var onSaveStylePreset: (() -> Void)? = nil
    var onImg2Prompt: (() -> Void)? = nil
    var onActivateEmptyCanvas: (() -> Void)? = nil

    @State private var scrolledIndex: Int?
    @State private var previousPhaseSignature: PhaseTransitionSignature?
    @State private var revealingSlotIndex: Int?
    @State private var revealStyle: CompletionRevealStyle = .streamedCurtain
    @State private var revealOverlayOpacity: Double = 1.0
    @State private var revealArtworkBlur: CGFloat = 0
    @State private var revealArtworkScale: CGFloat = 1.0
    @State private var revealArtworkOpacity: Double = 1.0
    @State private var revealSnapshotData: Data?
    @State private var revealCompletionToken = UUID()
    @State private var selectedArtworkHasTransparency = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            stageCanvas
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if shouldShowPageDots {
                pageDots(
                    count: model.phase.totalSlotCount,
                    selectedIndex: model.phase.selectedPageIndex,
                    completedCount: model.phase.availableImages.count,
                    activeGeneratingIndex: activeGeneratingSlotIndex
                )
                .transition(.opacity)
            }
        }
        .padding(.top, 8)
        .padding(.horizontal, 16)
        .padding(.bottom, shouldShowPageDots ? 0 : 12)
        .animation(AppMotion.snappy(reduceMotion: reduceMotion), value: shouldShowPageDots)
        .onAppear {
            if previousPhaseSignature == nil {
                previousPhaseSignature = phaseTransitionSignature
            }
        }
        .onChange(of: phaseTransitionSignature) { oldSig, newSig in
            previousPhaseSignature = newSig
            handlePhaseTransition(from: oldSig, to: newSig)
        }
        .onChange(of: model.errorState) { _, errorState in
            if errorState != nil, revealingSlotIndex != nil {
                cancelCompletionReveal()
            }
        }
        .task(id: revealCompletionToken) {
            await runCompletionDissolveIfNeeded()
        }
        .task(id: selectedArtworkTransparencyTaskKey) {
            await refreshSelectedArtworkTransparency()
        }
    }

    private var selectedArtworkTransparencyTaskKey: String {
        guard model.errorState == nil, let selected = model.phase.selectedImage else {
            return ""
        }
        return DataImageView.fingerprint(for: selected.data)
    }

    private func refreshSelectedArtworkTransparency() async {
        let key = selectedArtworkTransparencyTaskKey
        guard !key.isEmpty, let data = model.phase.selectedImage?.data else {
            selectedArtworkHasTransparency = false
            return
        }
        let hasAlpha = await Self.detectTransparency(in: data, cacheKey: key)
        guard !Task.isCancelled, selectedArtworkTransparencyTaskKey == key else { return }
        selectedArtworkHasTransparency = hasAlpha
    }

    @concurrent
    private nonisolated static func detectTransparency(in data: Data, cacheKey: String) async -> Bool {
        ImageTransparencyDetector.hasMeaningfulTransparency(in: data, cacheKey: cacheKey)
    }

    private var shouldShowPageDots: Bool {
        model.errorState == nil && !model.phase.isComparison && model.phase.totalSlotCount > 1
    }

    private var displayedAspectRatio: Double {
        model.displayedStageAspectRatio
    }

    private var phaseTransitionSignature: PhaseTransitionSignature {
        switch model.phase {
        case .idle:
            return PhaseTransitionSignature(
                isIdle: true,
                isGenerating: false,
                isComparison: false,
                availableCount: 0,
                selectedPageIndex: 0
            )
        case .generating(let batch):
            return PhaseTransitionSignature(
                isIdle: false,
                isGenerating: true,
                isComparison: batch.comparison != nil,
                availableCount: batch.completedImages.count,
                selectedPageIndex: batch.selectedIndex
            )
        case .completed(let images, let selectedIndex):
            return PhaseTransitionSignature(
                isIdle: false,
                isGenerating: false,
                isComparison: false,
                availableCount: images.count,
                selectedPageIndex: selectedIndex
            )
        case .completedComparison(let result, let selectedIndex):
            return PhaseTransitionSignature(
                isIdle: false,
                isGenerating: false,
                isComparison: true,
                availableCount: result.images.count,
                selectedPageIndex: selectedIndex
            )
        }
    }

    private var expectedTotalSteps: Int {
        model.selectedModel.isV5Medium ? 14 : max(1, model.steps)
    }

    private var hasFilledStage: Bool {
        model.errorState == nil && model.phase.totalSlotCount > 0
    }

    private var activeGeneratingSlotIndex: Int? {
        if case .generating(let batch) = model.phase {
            return batch.activeSampleIndex
        }
        return nil
    }

    @ViewBuilder
    private var stageCanvas: some View {
        Group {
            if let errorState = model.errorState {
                singleStageCard(filled: false, hasSettledSelectedArtwork: false) {
                    errorNoticeView(errorState: errorState)
                        .transition(.opacity)
                }
            } else if case .completedComparison(let result, _) = model.phase {
                RecipeComparisonStageView(
                    model: model,
                    result: result,
                    lightboxRegistry: lightboxRegistry,
                    onOpenLightboxAtIndex: openLightboxAtIndex
                )
                .transition(.opacity)
            } else if case .generating(let batch) = model.phase, let comparison = batch.comparison {
                RecipeComparisonLoadingStageView(
                    progress: comparison,
                    aspectRatio: displayedAspectRatio,
                    expectedSteps: expectedTotalSteps
                )
                .transition(.opacity)
            } else {
                let filled = hasFilledStage
                let hasSettledSelectedArtwork =
                    model.errorState == nil
                    && model.phase.selectedImage != nil
                    && revealingSlotIndex == nil
                singleStageCard(filled: filled, hasSettledSelectedArtwork: hasSettledSelectedArtwork) {
                    if model.phase.totalSlotCount > 0 {
                        stagePager(totalSlots: model.phase.totalSlotCount)
                    } else {
                        emptyCanvasPlaceholder
                            .transition(.opacity)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            if model.pendingStageImageDeletion != nil && !model.isLightboxPresented {
                UndoToastBanner(
                    message: gallery?.pendingDeletion?.bannerMessage ?? String(localized: "已删除 1 张作品"),
                    undoAccessibilityIdentifier: AccessibilityID.Gallery.undoDeleteButton,
                    onUndo: {
                        _ = model.undoPendingStageImageDeletion(gallery: gallery)
                    },
                    onDismiss: {
                        model.dismissPendingStageImageDeletion(gallery: gallery)
                    }
                )
                .padding(.bottom, 10)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(AppMotion.snappy(reduceMotion: reduceMotion), value: model.pendingStageImageDeletion != nil)
    }

    private func singleStageCard<Content: View>(
        filled: Bool,
        hasSettledSelectedArtwork: Bool,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let fillColor: Color =
            hasSettledSelectedArtwork
            ? .clear
            : (filled
                ? Color(.secondarySystemGroupedBackground).opacity(0.4)
                : (colorScheme == .dark
                    ? Color(.secondarySystemGroupedBackground).opacity(0.82)
                    : Color(.tertiarySystemFill).opacity(0.72)))

        return ZStack {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(fillColor)

            content()
        }
        .aspectRatio(displayedAspectRatio, contentMode: .fit)
        .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: displayedAspectRatio)
        .animation(.easeInOut(duration: reduceMotion ? 0.15 : 0.26), value: model.phase.isGenerating)
        .animation(.easeOut(duration: 0.2), value: model.errorState)
        .clipShape(.rect(cornerRadius: 22, style: .continuous))
        .overlay {
            if !filled {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color(.separator).opacity(0.55), lineWidth: 1)
            } else if selectedArtworkHasTransparency {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color(.separator).opacity(0.45), lineWidth: 0.5)
            }
        }
        .frame(maxWidth: horizontalSizeClass == .regular ? .infinity : 560)
        .background {
            ZoomTransitionSourceAnchor(
                key: GenerateLightboxTransitionRegistry.singleStageKey,
                registry: lightboxRegistry
            )
        }
    }

    private func handlePhaseTransition(from oldSig: PhaseTransitionSignature, to newSig: PhaseTransitionSignature) {
        let newAvailable = model.phase.availableImages

        if oldSig.isGenerating,
            !newSig.isComparison,
            model.errorState == nil,
            newSig.availableCount > oldSig.availableCount
        {
            let justCompletedIndex = newSig.availableCount - 1
            let usedStreamPreview =
                model.liveStream.didStream(slotIndex: justCompletedIndex)
                || (model.liveStream.activeSampleIndex == justCompletedIndex
                    && model.liveStream.hasStreamedCurrentSlot)
            if newSig.selectedPageIndex == justCompletedIndex, newAvailable.indices.contains(justCompletedIndex) {
                revealingSlotIndex = justCompletedIndex
                revealSnapshotData = newAvailable[justCompletedIndex].data
                if usedStreamPreview {
                    revealStyle = .streamedCurtain
                    revealOverlayOpacity = 1.0
                    revealArtworkBlur = 0
                    revealArtworkScale = 1.0
                    revealArtworkOpacity = 1.0
                } else {
                    revealStyle = .softFocusSettle
                    revealOverlayOpacity = 1.0
                    revealArtworkBlur = reduceMotion ? 0 : 14
                    revealArtworkScale = reduceMotion ? 1.0 : 1.035
                    revealArtworkOpacity = 0.0
                }
                revealCompletionToken = UUID()
            } else if revealingSlotIndex != nil {
                cancelCompletionReveal()
            }
            return
        }

        if newSig.isIdle {
            if revealingSlotIndex != nil {
                cancelCompletionReveal()
            } else {
                revealSnapshotData = nil
                revealOverlayOpacity = 1.0
                resetArtworkRevealTransforms()
            }
        } else if newSig.isGenerating {
            if !oldSig.isGenerating {
                revealingSlotIndex = nil
                revealSnapshotData = nil
                revealOverlayOpacity = 1.0
                resetArtworkRevealTransforms()
            } else if let revealing = revealingSlotIndex, newSig.selectedPageIndex != revealing {
                cancelCompletionReveal()
            }
        } else {
            if let revealing = revealingSlotIndex, newSig.selectedPageIndex != revealing {
                cancelCompletionReveal()
            } else if oldSig.isGenerating {
                // 用户取消生成回退或中途止步保留已有图，不再播放额外揭幕动画
                revealingSlotIndex = nil
                revealSnapshotData = nil
                revealOverlayOpacity = 1.0
                resetArtworkRevealTransforms()
            }
        }
    }

    private func resetArtworkRevealTransforms() {
        revealArtworkBlur = 0
        revealArtworkScale = 1.0
        revealArtworkOpacity = 1.0
    }

    private func cancelCompletionReveal() {
        revealCompletionToken = UUID()
        withAnimation(.easeOut(duration: 0.15)) {
            revealOverlayOpacity = 0.0
            resetArtworkRevealTransforms()
        }
        revealingSlotIndex = nil
        revealSnapshotData = nil
    }

    private func runCompletionDissolveIfNeeded() async {
        guard revealingSlotIndex != nil else { return }

        switch revealStyle {
        case .softFocusSettle:
            if reduceMotion {
                await Task.yield()
                guard !Task.isCancelled, revealingSlotIndex != nil else { return }
                withAnimation(.easeOut(duration: 0.15)) {
                    revealArtworkOpacity = 1.0
                    revealOverlayOpacity = 0.0
                }
                do {
                    try await Task.sleep(for: .milliseconds(165))
                } catch {
                    return
                }
            } else {
                await Task.yield()
                guard !Task.isCancelled, revealingSlotIndex != nil else { return }
                withAnimation(.smooth(duration: 0.46)) {
                    revealArtworkBlur = 0
                    revealArtworkScale = 1.0
                    revealArtworkOpacity = 1.0
                    revealOverlayOpacity = 0.0
                }
                do {
                    try await Task.sleep(for: .milliseconds(480))
                } catch {
                    return
                }
            }
        case .streamedCurtain:
            if reduceMotion {
                do {
                    try await Task.sleep(for: .milliseconds(45))
                } catch {
                    return
                }
                guard !Task.isCancelled, revealingSlotIndex != nil else { return }
                withAnimation(.easeOut(duration: 0.15)) {
                    revealOverlayOpacity = 0.0
                }
                do {
                    try await Task.sleep(for: .milliseconds(165))
                } catch {
                    return
                }
            } else {
                // 先让自上而下柔焦幕布滑到底部并等待底层成图首帧就绪，再平滑淡出叠加层
                do {
                    try await Task.sleep(for: .milliseconds(260))
                } catch {
                    return
                }
                guard !Task.isCancelled, revealingSlotIndex != nil else { return }
                withAnimation(.easeOut(duration: 0.28)) {
                    revealOverlayOpacity = 0.0
                }
                do {
                    try await Task.sleep(for: .milliseconds(300))
                } catch {
                    return
                }
            }
        }

        guard !Task.isCancelled, revealingSlotIndex != nil else { return }
        revealingSlotIndex = nil
        revealSnapshotData = nil
        revealOverlayOpacity = 1.0
        resetArtworkRevealTransforms()
    }

    @ViewBuilder
    private var emptyCanvasPlaceholder: some View {
        let ratioText = NovelParameterLabels.resolutionShortRatio(model.selectedResolution)
        let content = VStack(spacing: 8) {
            Image(systemName: AppSymbols.sparkleSingle)
                .font(.system(size: 30, weight: .light))
                .symbolRenderingMode(.hierarchical)
            Text(ratioText)
                .font(.footnote.weight(.semibold))
                .monospacedDigit()
                .opacity(0.75)
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(.rect)

        if let onActivateEmptyCanvas {
            Button(action: onActivateEmptyCanvas) {
                content
            }
            .buttonStyle(.plain)
            .accessibilityLabel("画布预览，当前比例 \(ratioText)")
            .accessibilityHint("轻点输入提示词")
        } else {
            content
                .accessibilityElement(children: .combine)
                .accessibilityLabel("画布预览，当前比例 \(ratioText)")
        }
    }

    private func stagePager(totalSlots: Int) -> some View {
        let safeIndex = min(max(model.phase.selectedPageIndex, 0), max(totalSlots - 1, 0))
        return ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(0..<totalSlots, id: \.self) { idx in
                    stageSlotCell(at: idx)
                        .containerRelativeFrame([.horizontal, .vertical])
                        .id(idx)
                }
            }
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.paging)
        .scrollDisabled(totalSlots <= 1)
        .scrollPosition(id: $scrolledIndex)
        .contentMargins(.zero, for: .scrollContent)
        .scrollEdgeEffectHidden(true, for: .all)
        .onAppear {
            scrolledIndex = safeIndex
        }
        .onChange(of: safeIndex) { _, newValue in
            if scrolledIndex != newValue {
                withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.2)) {
                    scrolledIndex = newValue
                }
            }
        }
        .onChange(of: totalSlots) { _, newTotal in
            if let current = scrolledIndex, current >= newTotal {
                scrolledIndex = max(0, newTotal - 1)
            }
        }
        .onChange(of: scrolledIndex) { _, newValue in
            if let newValue, (0..<totalSlots).contains(newValue), newValue != safeIndex {
                model.selectStagePage(at: newValue)
            }
        }
    }

    private func isSlotAwaitingRevealCommit(at idx: Int) -> Bool {
        guard revealingSlotIndex == nil,
            model.errorState == nil,
            let oldSig = previousPhaseSignature,
            oldSig.isGenerating
        else {
            return false
        }
        let currentSig = phaseTransitionSignature
        guard !currentSig.isComparison,
            currentSig.availableCount > oldSig.availableCount,
            idx == currentSig.availableCount - 1,
            currentSig.selectedPageIndex == idx
        else {
            return false
        }
        return true
    }

    @ViewBuilder
    private func stageSlotCell(at idx: Int) -> some View {
        let availableImages = model.phase.availableImages
        let hasImage = availableImages.indices.contains(idx)
        let awaitingRevealCommit = hasImage && isSlotAwaitingRevealCommit(at: idx)
        let activeRevealStyle: CompletionRevealStyle =
            if awaitingRevealCommit {
                model.liveStream.didStream(slotIndex: idx) ? .streamedCurtain : .softFocusSettle
            } else {
                revealStyle
            }
        let isSlotRevealing = hasImage && (revealingSlotIndex == idx || awaitingRevealCommit)
        let isSoftSettling = isSlotRevealing && activeRevealStyle == .softFocusSettle
        let isStreamedSettling = isSlotRevealing && activeRevealStyle == .streamedCurtain

        let effectiveOverlayOpacity: Double = awaitingRevealCommit ? 1.0 : revealOverlayOpacity
        let effectiveArtworkBlur: CGFloat =
            if !isSoftSettling {
                0
            } else if awaitingRevealCommit {
                reduceMotion ? 0 : 14
            } else {
                revealArtworkBlur
            }
        let effectiveArtworkScale: CGFloat =
            if !isSoftSettling {
                1.0
            } else if awaitingRevealCommit {
                reduceMotion ? 1.0 : 1.035
            } else {
                revealArtworkScale
            }
        let effectiveArtworkOpacity: Double =
            if !isSoftSettling {
                1.0
            } else if awaitingRevealCommit {
                0.0
            } else {
                revealArtworkOpacity
            }

        let generatingBatch: BatchGenerationState? =
            if case .generating(let batch) = model.phase {
                batch
            } else {
                nil
            }
        let isGeneratingSlot = !hasImage && generatingBatch != nil
        let shouldMountCloudLayer = isGeneratingSlot || isSlotRevealing

        ZStack {
            if hasImage {
                DataImageView(
                    data: availableImages[idx].data,
                    contentMode: .fit,
                    maxPixelSize: GalleryImagePipeline.defaultFullImageMaxPixelSize
                )
                .blur(radius: effectiveArtworkBlur)
                .scaleEffect(effectiveArtworkScale)
                .opacity(effectiveArtworkOpacity)
                .contentShape(.rect)
                .onTapGesture(perform: openLightbox)
                .contextMenu {
                    imageContextActions
                }
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("轻点全屏放大查看")
            }

            // 同槽位常驻云雾/揭幕层：仅由独立叶子视图订阅 `model.liveStream`，
            // 确保 28 步 SSE 中间帧推送期间外层 `GenerateStageView` 与分页容器零重绘。
            if shouldMountCloudLayer {
                StageGeneratingCloudLeaf(
                    liveStream: model.liveStream,
                    slotIndex: idx,
                    batchActiveSampleIndex: generatingBatch?.activeSampleIndex ?? idx,
                    totalSteps: expectedTotalSteps,
                    isGeneratingSlot: isGeneratingSlot,
                    isSlotRevealing: isSlotRevealing,
                    isStreamedSettling: isStreamedSettling,
                    revealSnapshotData: revealSnapshotData,
                    fallbackCompletedImageData: hasImage ? availableImages[idx].data : nil,
                    effectiveOverlayOpacity: effectiveOverlayOpacity
                )
                .id("slot-cloud-\(idx)")
            }

            if hasImage, !isSlotRevealing, let variant = availableImages[idx].variant {
                Text(NovelParameterLabels.generatedImageVariantTitle(variant))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.55), in: .capsule)
                    .padding(10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .allowsHitTesting(false)
            }
        }
    }

    private var imageContextActions: some View {
        GenerateArtworkMenuContent(
            model: model,
            onOpenEnhance: openEnhanceSheet,
            onOpenInpaint: openInpaintCanvas,
            onOpenSketchCanvas: openSketchCanvas,
            onGenerateVariations: triggerGenerateVariations,
            onOpenRefine: openRefineSheet,
            onLocalUpscale: onLocalUpscale,
            onSaveStylePreset: onSaveStylePreset,
            onImg2Prompt: onImg2Prompt,
            onSaveToPhotos: triggerSaveToPhotos
        )
    }

    private func errorNoticeView(errorState: GenerateErrorState) -> some View {
        VStack(spacing: 10) {
            Image(
                systemName: errorState.isInsufficientCredits
                    ? AppSymbols.insufficientCredits : AppSymbols.warning
            )
            .font(.system(size: 36, weight: .regular))
            .foregroundStyle(.secondary)

            Text(errorState.isInsufficientCredits ? "点数不足" : "生成失败")
                .font(.title3.bold())
                .foregroundStyle(.primary)

            Text(errorState.message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if !errorState.isInsufficientCredits {
                Button("重试", action: retryGeneration)
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.regular)
                    .padding(.top, 4)
            }
        }
        .padding(.horizontal, 28)
    }

    private func pageDots(
        count: Int,
        selectedIndex: Int,
        completedCount: Int,
        activeGeneratingIndex: Int?
    ) -> some View {
        let accessibilityProgressValue: String =
            if let activeGeneratingIndex {
                "已完成 \(completedCount.formatted()) 张，正在生成第 \((activeGeneratingIndex + 1).formatted()) 张"
            } else {
                ""
            }

        let dotAnimation: Animation = AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.28)

        return HStack(spacing: 2) {
            ForEach(0..<count, id: \.self) { index in
                let isSelected = index == selectedIndex
                let isCompleted = index < completedCount
                let isActiveGenerating = index == activeGeneratingIndex

                Button {
                    model.selectStagePage(at: index)
                } label: {
                    StagePageDotCapsule(
                        isSelected: isSelected,
                        isCompleted: isCompleted,
                        isActiveGenerating: isActiveGenerating,
                        reduceMotion: reduceMotion
                    )
                    .frame(minWidth: 26, minHeight: 36)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .animation(AppMotion.snappy(reduceMotion: reduceMotion), value: selectedIndex)
        .animation(dotAnimation, value: completedCount)
        .animation(dotAnimation, value: activeGeneratingIndex)
        .frame(height: 36)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("第 \((selectedIndex + 1).formatted()) 张，共 \(count.formatted()) 张")
        .accessibilityValue(accessibilityProgressValue)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                if selectedIndex + 1 < count {
                    model.selectStagePage(at: selectedIndex + 1)
                }
            case .decrement:
                if selectedIndex > 0 {
                    model.selectStagePage(at: selectedIndex - 1)
                }
            @unknown default:
                break
            }
        }
    }

    private func triggerSaveToPhotos() {
        Task {
            await model.saveSelectedImageToPhotos()
        }
    }

    private func openRefineSheet() {
        model.activeSheet = .refine
    }

    private func openEnhanceSheet() {
        model.activeSheet = .enhance
    }

    private func triggerGenerateVariations() {
        model.generateVariationsForSelectedImage()
    }

    private func openInpaintCanvas() {
        model.openInpaintSession()
    }

    private func openSketchCanvas() {
        model.openSketchCanvasForSelectedImage()
    }

    private func openLightbox() {
        model.isLightboxPresented = true
    }

    private func openLightboxAtIndex(_ index: Int) {
        model.selectStagePage(at: index)
        model.isLightboxPresented = true
    }

    private func retryGeneration() {
        model.dismissError()
        model.startGeneration()
    }
}

/// 隔离订阅 `LiveStreamPreviewModel` 高频流式中间帧的最小生成云雾叶子视图，
/// 避免 SSE 28 步预览推送触发 `GenerateStageView` 与分页容器整树重绘。
private struct StageGeneratingCloudLeaf: View {
    let liveStream: LiveStreamPreviewModel
    let slotIndex: Int
    let batchActiveSampleIndex: Int
    let totalSteps: Int
    let isGeneratingSlot: Bool
    let isSlotRevealing: Bool
    let isStreamedSettling: Bool
    let revealSnapshotData: Data?
    let fallbackCompletedImageData: Data?
    let effectiveOverlayOpacity: Double

    var body: some View {
        let isLiveActiveSlot = isGeneratingSlot && slotIndex == batchActiveSampleIndex
        let matchesLiveSlot = isLiveActiveSlot && liveStream.activeSampleIndex == slotIndex
        let cloudPreviewData: Data? =
            if isGeneratingSlot {
                matchesLiveSlot ? liveStream.previewData : nil
            } else if isStreamedSettling {
                revealSnapshotData ?? fallbackCompletedImageData
            } else {
                nil
            }
        let cloudPreviewFingerprint: String? =
            if isGeneratingSlot, matchesLiveSlot {
                liveStream.previewFingerprint
            } else {
                nil
            }
        let cloudCompletedSteps: Int? =
            if isGeneratingSlot {
                matchesLiveSlot ? liveStream.completedSteps : 0
            } else if isStreamedSettling {
                totalSteps
            } else {
                nil
            }
        let cloudIsQueued = isGeneratingSlot && slotIndex != batchActiveSampleIndex

        GenerateCloudAnimationView(
            previewData: cloudPreviewData,
            precomputedFingerprint: cloudPreviewFingerprint,
            completedSteps: cloudCompletedSteps,
            totalSteps: totalSteps,
            isCompleting: isSlotRevealing,
            isQueued: cloudIsQueued
        )
        .opacity(isSlotRevealing ? effectiveOverlayOpacity : 1.0)
        .allowsHitTesting(false)
    }
}

/// 隔离分页点脉冲呼吸动画至 Render Server `.repeatForever()`，替代 120fps `TimelineView` 主线程重建。
private struct StagePageDotCapsule: View {
    let isSelected: Bool
    let isCompleted: Bool
    let isActiveGenerating: Bool
    let reduceMotion: Bool

    @State private var isPulsing = false

    private var capsuleWidth: CGFloat {
        if isActiveGenerating {
            isSelected ? 22 : 14
        } else if isSelected {
            16
        } else {
            7
        }
    }

    private var fillStyle: Color {
        if isCompleted {
            isSelected ? Color.accentColor : Color.secondary.opacity(0.42)
        } else if isActiveGenerating {
            Color.accentColor.opacity(isPulsing ? 0.38 : 0.14)
        } else {
            .clear
        }
    }

    private var strokeStyle: Color {
        if isCompleted {
            .clear
        } else if isActiveGenerating {
            Color.accentColor.opacity(isPulsing ? 0.96 : (isSelected ? 0.55 : 0.42))
        } else if isSelected {
            Color.accentColor
        } else {
            Color.secondary.opacity(0.32)
        }
    }

    var body: some View {
        Capsule()
            .fill(fillStyle)
            .overlay {
                Capsule()
                    .strokeBorder(strokeStyle, lineWidth: 1.5)
            }
            .frame(width: capsuleWidth, height: 7)
            .onAppear {
                syncPulse()
            }
            .onChange(of: isActiveGenerating) { _, _ in
                syncPulse()
            }
            .onChange(of: reduceMotion) { _, _ in
                syncPulse()
            }
    }

    private func syncPulse() {
        guard isActiveGenerating, !isCompleted, !reduceMotion else {
            withAnimation(.easeOut(duration: 0.12)) {
                isPulsing = false
            }
            return
        }
        isPulsing = false
        withAnimation(.easeInOut(duration: 0.95).repeatForever(autoreverses: true)) {
            isPulsing = true
        }
    }
}

#if DEBUG
    #Preview {
        GenerateStageView(
            model: GenerateModel.preview(),
            lightboxRegistry: GenerateLightboxTransitionRegistry()
        )
        .background(Color(.systemGroupedBackground))
    }
#endif
