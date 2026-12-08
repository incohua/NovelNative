import NovelCore
import SwiftUI

/// 生成页上方画布区（常驻画布容器：空态轮廓、ChatGPT 风格渐进清晰生成层、多图分页成图与画布内异常提示）。
struct GenerateStageView: View {
    private struct PhaseTransitionSignature: Equatable {
        let isIdle: Bool
        let isGenerating: Bool
        let availableCount: Int
        let selectedPageIndex: Int
    }

    @Bindable var model: GenerateModel
    let lightboxNamespace: Namespace.ID
    var onSaveStylePreset: (() -> Void)? = nil
    var onImg2Prompt: (() -> Void)? = nil

    @State private var scrolledIndex: Int?
    @State private var revealingSlotIndex: Int?
    @State private var revealOverlayOpacity: Double = 1.0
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
        .onChange(of: phaseTransitionSignature) { oldSig, newSig in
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
        model.errorState == nil && model.phase.totalSlotCount > 1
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
                availableCount: 0,
                selectedPageIndex: 0
            )
        case .generating(let batch):
            return PhaseTransitionSignature(
                isIdle: false,
                isGenerating: true,
                availableCount: batch.completedImages.count,
                selectedPageIndex: batch.selectedIndex
            )
        case .completed(let images, let selectedIndex):
            return PhaseTransitionSignature(
                isIdle: false,
                isGenerating: false,
                availableCount: images.count,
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

    private var stageCanvas: some View {
        let filled = hasFilledStage
        let hasSettledSelectedArtwork =
            model.errorState == nil
            && model.phase.selectedImage != nil
            && revealingSlotIndex == nil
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

            // 常驻分页画布容器：生成中与完成后共用同一 ScrollView，消除末张落定时的销毁重排与页码跳变
            if let errorState = model.errorState {
                errorNoticeView(errorState: errorState)
                    .transition(.opacity)
            } else if model.phase.totalSlotCount > 0 {
                stagePager(totalSlots: model.phase.totalSlotCount)
            } else {
                emptyCanvasPlaceholder
                    .transition(.opacity)
            }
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
        .matchedTransitionSource(id: "generate-stage-artwork", in: lightboxNamespace)
    }

    private func handlePhaseTransition(from oldSig: PhaseTransitionSignature, to newSig: PhaseTransitionSignature) {
        let newAvailable = model.phase.availableImages

        if oldSig.isGenerating,
            model.errorState == nil,
            newSig.availableCount > oldSig.availableCount
        {
            let justCompletedIndex = newSig.availableCount - 1
            if newSig.selectedPageIndex == justCompletedIndex, newAvailable.indices.contains(justCompletedIndex) {
                revealingSlotIndex = justCompletedIndex
                revealSnapshotData = newAvailable[justCompletedIndex].data
                revealOverlayOpacity = 1.0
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
            }
        } else if newSig.isGenerating {
            if !oldSig.isGenerating {
                revealingSlotIndex = nil
                revealSnapshotData = nil
                revealOverlayOpacity = 1.0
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
            }
        }
    }

    private func cancelCompletionReveal() {
        revealCompletionToken = UUID()
        withAnimation(.easeOut(duration: 0.15)) {
            revealOverlayOpacity = 0.0
        }
        revealingSlotIndex = nil
        revealSnapshotData = nil
    }

    private func runCompletionDissolveIfNeeded() async {
        guard revealingSlotIndex != nil else { return }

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
                try await Task.sleep(for: .milliseconds(280))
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

        guard !Task.isCancelled, revealingSlotIndex != nil else { return }
        revealingSlotIndex = nil
        revealSnapshotData = nil
        revealOverlayOpacity = 1.0
    }

    private var emptyCanvasPlaceholder: some View {
        VStack(spacing: 8) {
            Image(systemName: AppSymbols.sparkleSingle)
                .font(.system(size: 30, weight: .light))
                .symbolRenderingMode(.hierarchical)
            Text(NovelParameterLabels.resolutionShortRatio(model.selectedResolution))
                .font(.footnote.weight(.semibold))
                .monospacedDigit()
                .opacity(0.75)
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("画布预览，当前比例 \(NovelParameterLabels.resolutionShortRatio(model.selectedResolution))")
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

    @ViewBuilder
    private func stageSlotCell(at idx: Int) -> some View {
        let availableImages = model.phase.availableImages
        if availableImages.indices.contains(idx) {
            ZStack {
                DataImageView(
                    data: availableImages[idx].data,
                    contentMode: .fit,
                    maxPixelSize: GalleryImagePipeline.defaultFullImageMaxPixelSize
                )
                .contentShape(.rect)
                .onTapGesture(perform: openLightbox)
                .contextMenu {
                    imageContextActions
                }
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("轻点全屏放大查看")

                if revealingSlotIndex == idx, let revealSnapshotData {
                    GenerateCloudAnimationView(
                        previewData: revealSnapshotData,
                        completedSteps: expectedTotalSteps,
                        totalSteps: expectedTotalSteps,
                        isCompleting: true
                    )
                    .opacity(revealOverlayOpacity)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                } else if let variant = availableImages[idx].variant {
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
        } else if case .generating(let batch) = model.phase {
            let isActiveSlot = idx == batch.activeSampleIndex
            GenerateCloudAnimationView(
                previewData: isActiveSlot ? batch.previewData : nil,
                completedSteps: isActiveSlot ? batch.completedSteps : 0,
                totalSteps: expectedTotalSteps,
                isCompleting: false,
                isQueued: !isActiveSlot
            )
            .id("slot-cloud-\(idx)")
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

        let shouldPulseActiveSlot = !reduceMotion && activeGeneratingIndex != nil
        let dotAnimation: Animation = reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.28)

        return TimelineView(.animation(paused: !shouldPulseActiveSlot)) { context in
            let elapsed = shouldPulseActiveSlot ? context.date.timeIntervalSinceReferenceDate : 0.0
            let pulseWave = shouldPulseActiveSlot ? (sin(elapsed * 3.0) + 1.0) * 0.5 : 0.5
            let activeRingOpacity = shouldPulseActiveSlot ? (0.42 + 0.58 * pulseWave) : 0.72
            let activeFillOpacity = shouldPulseActiveSlot ? (0.14 + 0.24 * pulseWave) : 0.22
            let shimmerPhase = shouldPulseActiveSlot ? (elapsed.truncatingRemainder(dividingBy: 1.5) / 1.5) : 0.5

            HStack(spacing: 7) {
                ForEach(0..<count, id: \.self) { index in
                    let isSelected = index == selectedIndex
                    let isCompleted = index < completedCount
                    let isActiveGenerating = index == activeGeneratingIndex
                    let capsuleWidth: CGFloat =
                        if isActiveGenerating {
                            isSelected ? 22 : 14
                        } else if isSelected {
                            16
                        } else {
                            7
                        }
                    let fillStyle: Color =
                        if isCompleted {
                            isSelected ? Color.accentColor : Color.secondary.opacity(0.42)
                        } else if isActiveGenerating {
                            Color.accentColor.opacity(activeFillOpacity)
                        } else {
                            .clear
                        }
                    let strokeStyle: Color =
                        if isCompleted {
                            .clear
                        } else if isActiveGenerating {
                            Color.accentColor.opacity(isSelected ? max(0.55, activeRingOpacity) : activeRingOpacity)
                        } else if isSelected {
                            Color.accentColor
                        } else {
                            Color.secondary.opacity(0.32)
                        }

                    Capsule()
                        .fill(fillStyle)
                        .overlay {
                            if isActiveGenerating && !isCompleted && !reduceMotion {
                                let shimmerCenter = -0.3 + shimmerPhase * 1.6
                                LinearGradient(
                                    stops: [
                                        .init(color: .clear, location: max(0.0, shimmerCenter - 0.32)),
                                        .init(
                                            color: Color.white.opacity(colorScheme == .dark ? 0.34 : 0.60),
                                            location: min(1.0, max(0.0, shimmerCenter))
                                        ),
                                        .init(color: .clear, location: min(1.0, shimmerCenter + 0.32)),
                                    ],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                                .clipShape(.capsule)
                            }
                        }
                        .overlay {
                            Capsule()
                                .strokeBorder(strokeStyle, lineWidth: 1.5)
                        }
                        .frame(width: capsuleWidth, height: 7)
                        .padding(.vertical, 8)
                        .contentShape(.rect)
                        .onTapGesture {
                            model.selectStagePage(at: index)
                        }
                }
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.24), value: selectedIndex)
        .animation(dotAnimation, value: completedCount)
        .animation(dotAnimation, value: activeGeneratingIndex)
        .frame(height: 28)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("第 \((selectedIndex + 1).formatted()) 张，共 \(count.formatted()) 张")
        .accessibilityValue(accessibilityProgressValue)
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

    private func retryGeneration() {
        model.dismissError()
        model.startGeneration()
    }
}

#if DEBUG
    #Preview {
        @Previewable @Namespace var previewNamespace
        GenerateStageView(model: GenerateModel.preview(), lightboxNamespace: previewNamespace)
            .background(Color(.systemGroupedBackground))
    }
#endif
