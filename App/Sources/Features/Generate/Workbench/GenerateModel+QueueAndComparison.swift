import Foundation
import NovelCore

/// 非阻塞生成队列调度与双配方并发 A/B 对比生成扩展。
extension GenerateModel {
    /// 仅在主画布为空（`.idle`）且未打开全屏灯箱、局部重绘或涂鸦画布时，才自动把后台队列完成的新成图上屏；
    /// 若用户当前正在浏览已有成图，后台新图静默落盘图库，绝不强行顶掉正在查看的画面。
    var canPresentCompletedQueueResultOnStage: Bool {
        phase == .idle && !isLightboxPresented && !isInpaintPresented && activeSketchSession == nil
    }

    // MARK: - 双配方对比选择管理

    /// 设置双配方对比的两个槽位（自动拦截归档项或相同配方）。
    func setStyleComparison(presetA: UUID?, presetB: UUID?) {
        let validA = presetA.flatMap { id in
            stylePresets.first(where: { $0.id == id && !$0.isArchived })?.id
        }
        let validB = presetB.flatMap { id in
            stylePresets.first(where: { $0.id == id && !$0.isArchived })?.id
        }
        if let validA, let validB, validA != validB {
            activeStylePresetID = validA
            comparisonStylePresetID = validB
        } else {
            activeStylePresetID = validA ?? validB
            comparisonStylePresetID = nil
        }
    }

    /// 退出双配方对比，仅保留槽位 A 作为单配方（若 `clearAll` 为真则同时清除槽位 A）。
    func clearStyleComparison(clearAll: Bool = false) {
        comparisonStylePresetID = nil
        if clearAll {
            activeStylePresetID = nil
        }
    }

    /// 互换双配方对比中的 A / B 两个配方槽位。
    func swapStyleComparisonRecipes() {
        guard let a = activeStylePresetID, let b = comparisonStylePresetID, a != b else { return }
        activeStylePresetID = b
        comparisonStylePresetID = a
    }

    /// 在对比选择界面轻点配方：依次填入空槽位 A / B，再次点击已选槽位则取消该槽位。
    func toggleStyleComparisonSelection(_ id: UUID) {
        guard let target = stylePresets.first(where: { $0.id == id && !$0.isArchived }) else { return }
        if activeStylePresetID == target.id {
            if let existingB = comparisonStylePresetID {
                activeStylePresetID = existingB
                comparisonStylePresetID = nil
            } else {
                activeStylePresetID = nil
            }
            return
        }
        if comparisonStylePresetID == target.id {
            comparisonStylePresetID = nil
            return
        }
        if activeStylePresetID == nil {
            activeStylePresetID = target.id
        } else {
            comparisonStylePresetID = target.id
        }
    }

    // MARK: - 非阻塞入队与停止控制

    /// 快照当前工作台状态并立即加入非阻塞生成队列；空闲时即刻启动，忙碌时无阻塞排队。
    func enqueueAndStartGeneration() {
        cancelMagicPrompt()

        let service: any ImageService
        do {
            service = try settings.makeActiveImageService()
        } catch {
            if error == .missingToken {
                onRequireOnboarding?()
            }
            errorState = .from(error)
            return
        }

        params.outputFormat = settings.defaultOutputFormat

        let referenceSnapshot = QueueReferenceSnapshot(
            manualVibeItems: referenceDraft.vibeItems,
            normalizeVibeStrength: referenceDraft.normalizeVibeStrength,
            hasEnabledPreciseReferences: referenceDraft.hasEnabledPreciseReferences
        )

        let job: GenerationQueueJob
        if let recipeA = activeStylePreset, let recipeB = comparisonStylePreset, recipeA.id != recipeB.id {
            let baseSnapshot = params
            if service.supportsVibeTransfer,
                hasIncompatibleEncodingOnlyVibes(
                    for: baseSnapshot.model,
                    recipeAttachments: recipeA.vibeAttachments
                )
                    || hasIncompatibleEncodingOnlyVibes(
                        for: baseSnapshot.model,
                        recipeAttachments: recipeB.vibeAttachments
                    )
            {
                actionAlertMessage = String(localized: "当前预编码风格参考不支持所选模型，请切换对应模型后再生成")
                return
            }
            job = GenerationQueueJob(
                promptPreview: makeQueuePromptPreview(from: baseSnapshot.prompt),
                expectedImageCount: 2,
                payload: .recipeComparison(
                    baseParams: baseSnapshot,
                    seedMode: activeSeedMode,
                    startAtBaseSeed: pendingFreshManualSeed,
                    recipeA: RecipeComparisonInput(preset: recipeA),
                    recipeB: RecipeComparisonInput(preset: recipeB),
                    referenceSnapshot: referenceSnapshot
                )
            )
        } else {
            let requestSnapshot = resolvedParamsForGeneration()
            let stylePresetID = activeStylePreset?.id
            let stylePresetName = activeStylePreset?.name
            let stylePresetPrompt = activeStylePreset?.positivePrompt
            let recipeVibeAttachments = activeStylePreset?.vibeAttachments ?? []
            let focusedSnapshot = requestSnapshot.img2img?.maskData != nil ? activeFocusedInpaintContext : nil

            if service.supportsVibeTransfer,
                hasIncompatibleEncodingOnlyVibes(
                    for: requestSnapshot.model,
                    recipeAttachments: recipeVibeAttachments
                )
            {
                actionAlertMessage = String(localized: "当前预编码风格参考不支持所选模型，请切换对应模型后再生成")
                return
            }

            job = GenerationQueueJob(
                promptPreview: makeQueuePromptPreview(from: positivePrompt, fallback: stylePresetName),
                expectedImageCount: max(1, requestSnapshot.sampleCount),
                payload: .standard(
                    params: requestSnapshot,
                    seedMode: activeSeedMode,
                    startAtBaseSeed: pendingFreshManualSeed,
                    stylePresetID: stylePresetID,
                    stylePresetName: stylePresetName,
                    stylePresetPrompt: stylePresetPrompt,
                    recipeVibeAttachments: recipeVibeAttachments,
                    referenceSnapshot: referenceSnapshot,
                    focusedInpaintContext: focusedSnapshot,
                    useStreaming: settings.streamingEnabled
                )
            )
        }

        submitFeedbackCount += 1

        // 若正在执行放大/精修等非队列画布工具，强制排入等待队列，绝不抢占 `activeJob` 造成假运行状态；
        // 若队列空闲且画布未执行其它工具，则立即启动。
        let shouldLaunchImmediately = queue.enqueue(job, forceQueued: phase.isGenerating)
        syncCoarsePhaseFlags()

        if shouldLaunchImmediately {
            backgroundGuard.begin(name: "NovelNative.GenerateImage")
            launchQueueJob(job, service: service, updatesStageDuringExecution: true)
        }
    }

    /// 当非队列画布加工工具（增强 / 放大 / 精修）结束时，若期间已有新排队的生图任务，则无缝接力执行。
    func drainPendingQueueAfterProcessingToolIfNeeded() {
        guard activeGenerationToken == nil, !phase.isGenerating else { return }
        if let active = queue.activeJob {
            backgroundGuard.begin(name: "NovelNative.GenerateImage")
            let takeOverStage = phase == .idle
            startDequeuedJob(active, updatesStageDuringExecution: takeOverStage)
        } else if let nextJob = queue.finishActiveAndDequeueNext() {
            backgroundGuard.begin(name: "NovelNative.GenerateImage")
            let takeOverStage = phase == .idle
            startDequeuedJob(nextJob, updatesStageDuringExecution: takeOverStage)
        }
    }

    /// 取消等待队列中指定的一条尚未开始执行的任务。
    func cancelQueuedJob(id: UUID) {
        _ = queue.cancelQueued(id: id)
        syncCoarsePhaseFlags()
    }

    /// 仅停止当前正在执行的任务；若等待队列中仍有下一条任务，则自动继续执行下一条。
    func stopCurrentGeneration() {
        let partialImages: [GeneratedImage]
        let currentSelectedIndex: Int
        let stageWasGenerating: Bool
        if case .generating(let batch) = phase {
            partialImages = batch.completedImages
            currentSelectedIndex = batch.selectedIndex
            stageWasGenerating = true
        } else {
            partialImages = []
            currentSelectedIndex = 0
            stageWasGenerating = false
        }

        activeGenerationToken = nil
        generationTask?.cancel()
        generationTask = nil
        clearActiveRecoveryMetadata()

        if stageWasGenerating {
            liveStream.reset()
            if !partialImages.isEmpty {
                let safeIndex = min(max(currentSelectedIndex, 0), partialImages.count - 1)
                let completed = GenerationPhase.completed(images: partialImages, selectedIndex: safeIndex)
                previousCompletedPhase = completed
                previousCompletedDimensions = completedImageDimensions
                phase = completed
            } else if let previousCompletedPhase {
                completedImageDimensions = previousCompletedDimensions
                phase = previousCompletedPhase
            } else {
                completedImageDimensions = []
                phase = .idle
            }
        }

        if let nextJob = queue.finishActiveAndDequeueNext() {
            syncCoarsePhaseFlags()
            let takeOverStage = stageWasGenerating && partialImages.isEmpty
            startDequeuedJob(nextJob, updatesStageDuringExecution: takeOverStage)
        } else {
            backgroundGuard.end()
            syncCoarsePhaseFlags()
        }
    }

    /// 停止当前生成任务并清空全部排队任务（同时立即释放后台保活守卫与恢复元数据）。
    func stopAllQueuedAndActiveGeneration() {
        let partialImages: [GeneratedImage]
        let currentSelectedIndex: Int
        let stageWasGenerating: Bool
        if case .generating(let batch) = phase {
            partialImages = batch.completedImages
            currentSelectedIndex = batch.selectedIndex
            stageWasGenerating = true
        } else {
            partialImages = []
            currentSelectedIndex = 0
            stageWasGenerating = false
        }

        activeGenerationToken = nil
        generationTask?.cancel()
        generationTask = nil
        queue.resetAll()
        clearActiveRecoveryMetadata()
        backgroundGuard.end()

        if stageWasGenerating {
            liveStream.reset()
            if !partialImages.isEmpty {
                let safeIndex = min(max(currentSelectedIndex, 0), partialImages.count - 1)
                let completed = GenerationPhase.completed(images: partialImages, selectedIndex: safeIndex)
                previousCompletedPhase = completed
                previousCompletedDimensions = completedImageDimensions
                phase = completed
            } else if let previousCompletedPhase {
                completedImageDimensions = previousCompletedDimensions
                phase = previousCompletedPhase
            } else {
                completedImageDimensions = []
                phase = .idle
            }
        }
        syncCoarsePhaseFlags()
    }

    // MARK: - 内部队列启动与推进

    private func launchQueueJob(
        _ job: GenerationQueueJob,
        service: any ImageService,
        updatesStageDuringExecution: Bool
    ) {
        if updatesStageDuringExecution {
            switch phase {
            case .completed, .completedComparison:
                previousCompletedPhase = phase
                previousCompletedDimensions = completedImageDimensions
            case .idle, .generating:
                break
            }
            completedImageDimensions = []
            errorState = nil

            let comparisonProgress: ComparisonGenerationProgress? =
                if case .recipeComparison(_, _, _, let recipeA, let recipeB, _) = job.payload {
                    ComparisonGenerationProgress(recipeAName: recipeA.name, recipeBName: recipeB.name)
                } else {
                    nil
                }

            liveStream.beginBatch(initialSlotIndex: 0, completedSteps: 0)
            phase = .generating(
                BatchGenerationState(
                    totalCount: job.expectedImageCount,
                    completedImages: [],
                    previewData: nil,
                    completedSteps: 0,
                    selectedIndex: 0,
                    comparison: comparisonProgress
                )
            )
        }

        generationTask?.cancel()
        let runToken = UUID()
        activeGenerationToken = runToken
        syncCoarsePhaseFlags()

        generationTask = Task { [weak self] in
            guard let self else { return }
            switch job.payload {
            case .standard(
                let requestSnapshot,
                let seedMode,
                let startAtBaseSeed,
                let stylePresetID,
                let stylePresetName,
                let stylePresetPrompt,
                let recipeVibeAttachments,
                let referenceSnapshot,
                let focusedInpaintContext,
                let useStreaming
            ):
                _ = await self.executeGeneration(
                    service: service,
                    initialParams: requestSnapshot,
                    seedMode: seedMode,
                    startAtBaseSeed: startAtBaseSeed,
                    stylePresetID: stylePresetID,
                    stylePresetName: stylePresetName,
                    stylePresetPrompt: stylePresetPrompt,
                    recipeVibeAttachments: recipeVibeAttachments,
                    referenceSnapshot: referenceSnapshot,
                    focusedInpaintContext: focusedInpaintContext,
                    useStreaming: useStreaming,
                    updatesStageDuringExecution: updatesStageDuringExecution
                )

            case .recipeComparison(
                let baseSnapshot,
                let seedMode,
                let startAtBaseSeed,
                let recipeA,
                let recipeB,
                let referenceSnapshot
            ):
                _ = await self.executeRecipeComparison(
                    service: service,
                    baseParamsSnapshot: baseSnapshot,
                    seedMode: seedMode,
                    startAtBaseSeed: startAtBaseSeed,
                    recipeA: recipeA,
                    recipeB: recipeB,
                    referenceSnapshot: referenceSnapshot,
                    updatesStageDuringExecution: updatesStageDuringExecution
                )
            }

            guard self.activeGenerationToken == runToken else { return }
            self.clearActiveRecoveryMetadata()
            self.activeGenerationToken = nil
            self.generationTask = nil

            if let nextJob = self.queue.finishActiveAndDequeueNext() {
                // 队列仍有待出任务时保留前一张已落定的成图在画布上，仅当画布当前没有成图时接管画布加载态
                let takeOverStage = self.phase == .idle || self.phase.isGenerating
                self.startDequeuedJob(nextJob, updatesStageDuringExecution: takeOverStage)
            } else {
                self.backgroundGuard.end()
                self.syncCoarsePhaseFlags()
            }
        }
    }

    private func startDequeuedJob(_ job: GenerationQueueJob, updatesStageDuringExecution: Bool) {
        let service: any ImageService
        do {
            service = try settings.makeActiveImageService()
        } catch {
            if error == .missingToken {
                onRequireOnboarding?()
            }
            actionAlertMessage = APIErrorMessage.message(for: error)
            if let next = queue.finishActiveAndDequeueNext() {
                startDequeuedJob(next, updatesStageDuringExecution: updatesStageDuringExecution)
            } else {
                backgroundGuard.end()
                syncCoarsePhaseFlags()
            }
            return
        }
        launchQueueJob(job, service: service, updatesStageDuringExecution: updatesStageDuringExecution)
    }

    // MARK: - 双配方并发 A/B 对比执行

    private func executeRecipeComparison(
        service: any ImageService,
        baseParamsSnapshot: ImageGenerationParams,
        seedMode: SeedMode,
        startAtBaseSeed: Bool,
        recipeA: RecipeComparisonInput,
        recipeB: RecipeComparisonInput,
        referenceSnapshot: QueueReferenceSnapshot,
        updatesStageDuringExecution: Bool
    ) async -> Bool {
        do throws(APIError) {
            var preparedBase = baseParamsSnapshot
            preparedBase.sampleCount = 1

            let hasEnabledDirectorRefs =
                preparedBase.directorReferences.contains(where: \.isEnabled)
                || referenceSnapshot.hasEnabledPreciseReferences
            let isInfillAction = preparedBase.img2img?.maskData != nil
            let allowsPreciseRefs = !isInfillAction || !preparedBase.model.isV5Family
            if allowsPreciseRefs && hasEnabledDirectorRefs {
                let isV5Target = preparedBase.model.isV5Family
                var normalizedRefs = preparedBase.directorReferences
                for index in normalizedRefs.indices where normalizedRefs[index].isEnabled {
                    let prepared: Data? =
                        if isV5Target {
                            await ReferenceImageNormalizer.normalizeDirectorReferenceV5(
                                normalizedRefs[index].imageData
                            )
                        } else {
                            await ReferenceImageNormalizer.normalizeDirectorReferenceV45(
                                normalizedRefs[index].imageData
                            )
                        }
                    if let prepared {
                        normalizedRefs[index].imageData = prepared
                    }
                    guard !Task.isCancelled else { return false }
                }
                preparedBase.directorReferences = normalizedRefs
            }

            let originalOriginSeed = preparedBase.seed
            let batchBaseSeed: UInt32
            let effectiveStartAtBaseSeed: Bool
            let lastCommittedSeed: UInt32?
            if let originSeed = originalOriginSeed,
                seedMode == .increment || seedMode == .decrement,
                let cursor = queue.seedCursor,
                cursor.originSeed == originSeed,
                cursor.mode == seedMode
            {
                batchBaseSeed = cursor.lastCommittedSeed
                effectiveStartAtBaseSeed = false
                lastCommittedSeed = cursor.lastCommittedSeed
            } else {
                batchBaseSeed = preparedBase.seed ?? ImageGenerationParams.randomSeed()
                effectiveStartAtBaseSeed = startAtBaseSeed
                lastCommittedSeed = preparedBase.seed
            }

            let sharedSeed: UInt32
            switch seedMode {
            case .random:
                sharedSeed = ImageGenerationParams.randomSeed()
            case .locked:
                sharedSeed = batchBaseSeed
            case .increment:
                sharedSeed = ImageGenerationParams.stepSeed(batchBaseSeed, by: effectiveStartAtBaseSeed ? 0 : 1)
            case .decrement:
                sharedSeed = ImageGenerationParams.stepSeed(batchBaseSeed, by: effectiveStartAtBaseSeed ? 0 : -1)
            }
            preparedBase.seed = sharedSeed

            var paramsA = mergeComparisonRecipe(recipeA, into: preparedBase)
            var paramsB = mergeComparisonRecipe(recipeB, into: preparedBase)

            let hasManualVibe =
                !referenceSnapshot.manualVibeItems.isEmpty
                && !hasEnabledDirectorRefs

            if service.supportsVibeTransfer, !hasEnabledDirectorRefs {
                if hasManualVibe {
                    let sharedManualVibes = try await resolveVibeReferencesIfNeeded(
                        service: service,
                        baseParams: preparedBase,
                        recipeAttachments: [],
                        manualVibeItemsOverride: referenceSnapshot.manualVibeItems,
                        hasEnabledPreciseReferencesOverride: referenceSnapshot.hasEnabledPreciseReferences
                    )
                    guard !Task.isCancelled else { return false }
                    let normalize =
                        referenceSnapshot.manualVibeItems.count >= 2 && referenceSnapshot.normalizeVibeStrength
                    paramsA.vibeReferences = sharedManualVibes
                    paramsA.normalizeVibeStrength = normalize
                    paramsB.vibeReferences = sharedManualVibes
                    paramsB.normalizeVibeStrength = normalize
                } else if preparedBase.img2img == nil {
                    if !recipeA.vibeAttachments.isEmpty {
                        paramsA.vibeReferences = try await resolveVibeReferencesIfNeeded(
                            service: service,
                            baseParams: paramsA,
                            recipeAttachments: recipeA.vibeAttachments,
                            manualVibeItemsOverride: [],
                            hasEnabledPreciseReferencesOverride: false
                        )
                        guard !Task.isCancelled else { return false }
                    }
                    if !recipeB.vibeAttachments.isEmpty {
                        paramsB.vibeReferences = try await resolveVibeReferencesIfNeeded(
                            service: service,
                            baseParams: paramsB,
                            recipeAttachments: recipeB.vibeAttachments,
                            manualVibeItemsOverride: [],
                            hasEnabledPreciseReferencesOverride: false
                        )
                        guard !Task.isCancelled else { return false }
                    }
                }
            }

            // 并发向服务端发起配方 A 与配方 B 的同种子生图，并分别注册独立后台恢复元数据；单侧失败不连坐另一侧已产出成图
            let snapshotA = paramsA
            let snapshotB = paramsB
            let recoveryTaskIDA = beginRecoveryTracking(
                params: snapshotA,
                stylePresetID: recipeA.presetID,
                stylePresetName: recipeA.name,
                stylePresetPrompt: recipeA.positivePrompt,
                isStreaming: false,
                replaceExisting: true
            )
            let recoveryTaskIDB = beginRecoveryTracking(
                params: snapshotB,
                stylePresetID: recipeB.presetID,
                stylePresetName: recipeB.name,
                stylePresetPrompt: recipeB.positivePrompt,
                isStreaming: false,
                replaceExisting: false
            )
            var imageA: GeneratedImage?
            var imageB: GeneratedImage?
            var errorA: APIError?
            var errorB: APIError?

            await withTaskGroup(of: (Int, Result<GeneratedImage, APIError>).self) { group in
                group.addTask {
                    do throws(APIError) {
                        let images = try await PendingGenerationRecoveryStore.withTaskID(recoveryTaskIDA) {
                            () async throws(APIError) in
                            try await service.generateImages(snapshotA)
                        }
                        guard var first = images.first else {
                            return (0, .failure(.invalidResponse))
                        }
                        first.index = 0
                        first.seed = first.seed ?? Int(sharedSeed)
                        if first.galleryRecordID == nil {
                            first.galleryRecordID = UUID()
                        }
                        return (0, .success(first))
                    } catch {
                        return (0, .failure(error))
                    }
                }

                group.addTask {
                    do throws(APIError) {
                        let images = try await PendingGenerationRecoveryStore.withTaskID(recoveryTaskIDB) {
                            () async throws(APIError) in
                            try await service.generateImages(snapshotB)
                        }
                        guard var first = images.first else {
                            return (1, .failure(.invalidResponse))
                        }
                        first.index = 1
                        first.seed = first.seed ?? Int(sharedSeed)
                        if first.galleryRecordID == nil {
                            first.galleryRecordID = UUID()
                        }
                        return (1, .success(first))
                    } catch {
                        return (1, .failure(error))
                    }
                }

                for await (slotIndex, outcome) in group {
                    clearActiveRecoveryMetadata(matching: slotIndex == 0 ? recoveryTaskIDA : recoveryTaskIDB)
                    guard !Task.isCancelled else { continue }
                    switch outcome {
                    case .success(let produced):
                        let sideRecipe = slotIndex == 0 ? recipeA : recipeB
                        var persistedParams = slotIndex == 0 ? snapshotA : snapshotB
                        persistedParams.outputFormat = produced.format ?? persistedParams.outputFormat
                        let dims =
                            DataImageView.pixelDimensions(from: produced.data) ?? persistedParams.resolution.dimensions
                        emitProducedImages(
                            [produced],
                            usedParams: persistedParams,
                            stylePresetID: sideRecipe.presetID,
                            stylePresetName: sideRecipe.name,
                            stylePresetPrompt: sideRecipe.positivePrompt,
                            resolvedDimensions: [dims]
                        )
                        queue.recordActiveSampleCompleted()

                        if slotIndex == 0 {
                            imageA = produced
                        } else {
                            imageB = produced
                        }

                        if updatesStageDuringExecution, case .generating(var current) = phase {
                            if slotIndex == 0 {
                                current.comparison?.imageA = produced
                            } else {
                                current.comparison?.imageB = produced
                            }
                            current.completedImages = [imageA, imageB].compactMap(\.self)
                            phase = .generating(current)
                        }
                    case .failure(let apiError):
                        if slotIndex == 0 {
                            errorA = apiError
                        } else {
                            errorB = apiError
                        }
                    }
                }
            }

            guard !Task.isCancelled else { return false }

            if imageA != nil || imageB != nil {
                if effectiveStartAtBaseSeed && baseParams.seed == lastCommittedSeed {
                    pendingFreshManualSeed = false
                }
                switch seedMode {
                case .increment, .decrement:
                    if let originSeed = originalOriginSeed {
                        queue.seedCursor = QueueSeedCursor(
                            originSeed: originSeed,
                            mode: seedMode,
                            lastCommittedSeed: sharedSeed
                        )
                    }
                    if activeSeedMode == seedMode && baseParams.seed == lastCommittedSeed {
                        baseParams.seed = sharedSeed
                    }
                default:
                    break
                }
            }

            if let imageA, let imageB {
                let result = RecipeComparisonResult(
                    sharedSeed: sharedSeed,
                    sideA: RecipeComparisonSide(
                        slotLabel: "A",
                        presetID: recipeA.presetID,
                        presetName: recipeA.name,
                        presetPrompt: recipeA.positivePrompt,
                        image: imageA
                    ),
                    sideB: RecipeComparisonSide(
                        slotLabel: "B",
                        presetID: recipeB.presetID,
                        presetName: recipeB.name,
                        presetPrompt: recipeB.positivePrompt,
                        image: imageB
                    )
                )
                let dimsA = DataImageView.pixelDimensions(from: imageA.data) ?? snapshotA.resolution.dimensions
                let dimsB = DataImageView.pixelDimensions(from: imageB.data) ?? snapshotB.resolution.dimensions
                let shouldPresent = updatesStageDuringExecution || canPresentCompletedQueueResultOnStage
                finalizeComparisonGeneration(
                    result,
                    dimensions: [dimsA, dimsB],
                    updateStage: shouldPresent
                )
                return true
            }

            if let surviving = imageA ?? imageB {
                let fallbackDims =
                    DataImageView.pixelDimensions(from: surviving.data) ?? preparedBase.resolution.dimensions
                let shouldPresent = updatesStageDuringExecution || canPresentCompletedQueueResultOnStage
                finalizeBatchGeneration(
                    [surviving],
                    dimensions: shouldPresent ? [fallbackDims] : nil,
                    updateStage: shouldPresent
                )
                let failedName = imageA == nil ? recipeA.name : recipeB.name
                let failedError = errorA ?? errorB ?? .invalidResponse
                actionAlertMessage = String(
                    localized: "「\(failedName)」生成失败：\(APIErrorMessage.message(for: failedError))"
                )
                return false
            }

            throw errorA ?? errorB ?? .invalidResponse
        } catch {
            guard !Task.isCancelled else { return false }
            if !queue.queuedJobs.isEmpty {
                actionAlertMessage = APIErrorMessage.message(for: error)
                if updatesStageDuringExecution {
                    restorePhaseAfterFailure()
                }
            } else if updatesStageDuringExecution {
                reportAPIError(error)
            } else {
                actionAlertMessage = APIErrorMessage.message(for: error)
            }
            return false
        }
    }

    private func finalizeComparisonGeneration(
        _ result: RecipeComparisonResult,
        dimensions: [(width: Int, height: Int)],
        updateStage: Bool
    ) {
        errorState = nil
        inpaintMaskState = InpaintMaskState()
        activeFocusedInpaintContext = nil
        if updateStage {
            liveStream.clearPreviewPayload()
            completedImageDimensions = dimensions
            let completed = GenerationPhase.completedComparison(result: result, selectedIndex: 0)
            previousCompletedPhase = completed
            previousCompletedDimensions = dimensions
            phase = completed
        }
        completionFeedbackCount += 1
        if settings.supportsSubscriptionForActiveProfile {
            Task {
                await settings.refreshSubscription(silent: true)
            }
        }
    }

    private func mergeComparisonRecipe(
        _ recipe: RecipeComparisonInput,
        into base: ImageGenerationParams
    ) -> ImageGenerationParams {
        var copy = base
        copy.prompt = PromptTagHelper.mergePrompts(copy.prompt, with: recipe.positivePrompt)
        if !recipe.negativePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            copy.negativePrompt = PromptTagHelper.mergePrompts(
                copy.negativePrompt,
                with: recipe.negativePrompt,
                placingAdditionFirst: false
            )
        }
        return copy
    }

    private func makeQueuePromptPreview(from prompt: String, fallback: String? = nil) -> String {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        if let fallback, !fallback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return fallback
        }
        return String(localized: "未填写正向提示词")
    }

    // MARK: - 一键合成并排对比图保存相册

    /// 后台合成高分辨率 A/B 并排对比图并写入系统相册。
    func saveComparisonCompositeToPhotos(_ result: RecipeComparisonResult) async {
        guard !isSavingComparisonComposite else { return }
        isSavingComparisonComposite = true
        defer { isSavingComparisonComposite = false }

        guard let pngData = await RecipeComparisonCompositeRenderer.renderSideBySidePNG(result: result) else {
            photoSaveErrorFeedbackCount += 1
            actionAlertMessage = String(localized: "合成对比图失败，请稍后重试")
            return
        }

        do {
            try await PhotoLibrarySaver.saveImageData(pngData)
            actionAlertMessage = nil
            photoSaveSuccessFeedbackCount += 1
        } catch {
            photoSaveErrorFeedbackCount += 1
            switch error {
            case .unauthorized:
                actionAlertMessage = String(localized: "未开启相册写入权限，请在系统设置中允许访问相册")
            case .saveFailed:
                actionAlertMessage = String(localized: "保存到相册失败，请稍后重试")
            }
        }
    }
}
