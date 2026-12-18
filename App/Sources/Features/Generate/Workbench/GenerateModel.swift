import Foundation
import NovelCore
import Observation
import Synchronization
import UIKit

/// 生成页/灯箱删图后的临时可撤销记录，支持单图删空退回主画布后仍保留 5 秒撤销恢复入口。
nonisolated struct PendingStageImageDeletion: Identifiable, Sendable {
    let id = UUID()
    let image: GeneratedImage
    let index: Int
    let galleryRecordID: UUID?
    let hadGalleryRecord: Bool
}

@MainActor
@Observable
final class GenerateModel {
    var baseParams: ImageGenerationParams {
        didSet {
            persistLastParametersIfNeeded()
        }
    }
    var positivePrompt: String = "" {
        didSet {
            updatePromptPresenceFlags()
            if !isApplyingMagicPromptUpdate && magicPromptState.canUndo(for: .positive)
                && positivePrompt != oldValue
            {
                clearMagicPromptUndo()
            }
        }
    }
    var negativePrompt: String = "" {
        didSet {
            updatePromptPresenceFlags()
            if !isApplyingMagicPromptUpdate && magicPromptState.canUndo(for: .negative)
                && negativePrompt != oldValue
            {
                clearMagicPromptUndo()
            }
        }
    }
    private(set) var isPositivePromptNonEmpty = false
    private(set) var isNegativePromptNonEmpty = false
    var isPromptEditing = false
    var promptEditorMode: PromptEditorMode = .text
    var activeSeedMode: SeedMode = .random
    var pendingFreshManualSeed = false
    /// 标签视图底部「添加标签」输入框的草稿。
    var tagDraft = ""

    var activePromptSegment: PromptSegment = .positive
    struct InpaintSessionPayload: Identifiable, Equatable {
        let id = UUID()
        let sourceImageData: Data
    }

    struct SketchSessionPayload: Identifiable, Equatable {
        let id = UUID()
        let sourceImageData: Data?
        let initialMode: SketchCanvasMode
    }

    var activeSheet: GenerateSheetDestination?
    var activeInpaintSession: InpaintSessionPayload? {
        get { referenceCanvas.activeInpaintSession }
        set { referenceCanvas.activeInpaintSession = newValue }
    }
    var activeSketchSession: SketchSessionPayload? {
        get { referenceCanvas.activeSketchSession }
        set { referenceCanvas.activeSketchSession = newValue }
    }
    var isInpaintPresented: Bool {
        referenceCanvas.activeInpaintSession != nil
    }
    var isLightboxPresented = false
    var referenceDraft: ReferenceDraft {
        get { referenceCanvas.referenceDraft }
        set { referenceCanvas.referenceDraft = newValue }
    }
    var inpaintMaskState: InpaintMaskState {
        get { referenceCanvas.inpaintMaskState }
        set { referenceCanvas.inpaintMaskState = newValue }
    }
    var activeFocusedInpaintContext: FocusedInpaintContext? {
        get { referenceCanvas.activeFocusedInpaintContext }
        set { referenceCanvas.activeFocusedInpaintContext = newValue }
    }

    var phase: GenerationPhase = .idle {
        didSet {
            syncCoarsePhaseFlags()
        }
    }
    /// 供父级容器（如导航栏按钮）做粗粒度订阅的只读标志，避免 SSE 中间帧高频重绘外层页面。
    private(set) var isGenerating = false
    private(set) var hasCompletedArtwork = false
    var completedImageDimensions: [(width: Int, height: Int)] = []
    var tagSuggestions: [TagSuggestion] {
        promptAssistant.tagSuggestions
    }
    var submitFeedbackCount = 0
    var completionFeedbackCount = 0
    var photoSaveSuccessFeedbackCount = 0
    var photoSaveErrorFeedbackCount = 0
    private(set) var isSavingPhoto = false
    var isSavingComparisonComposite = false
    var vibeCacheHitCount: Int {
        referenceCanvas.vibeCacheHitCount
    }
    var errorState: GenerateErrorState?
    var actionAlertMessage: String?
    var stylePresets: [StylePreset] {
        recipes.stylePresets
    }
    var pendingRecipeDeletion: StylePresetUndoDeletion? {
        recipes.pendingRecipeDeletion
    }
    private(set) var pendingStageImageDeletion: PendingStageImageDeletion?
    private(set) var parameterPresets: [GenerationParameterPreset] = []
    private(set) var pendingPostLightboxAction: PostLightboxAction?
    var magicPromptState: MagicPromptState {
        promptAssistant.magicPromptState
    }
    var magicPromptSuccessCount: Int {
        promptAssistant.magicPromptSuccessCount
    }
    var magicPromptErrorCount: Int {
        promptAssistant.magicPromptErrorCount
    }
    var isMagicPromptUnconfiguredAlertPresented: Bool {
        get { promptAssistant.isMagicPromptUnconfiguredAlertPresented }
        set { promptAssistant.isMagicPromptUnconfiguredAlertPresented = newValue }
    }
    var activeStylePresetID: UUID?
    /// 双配方对比时的第二套配方（槽位 B）；与 `activeStylePresetID`（槽位 A）同时有效且互异时进入双配方对比模式。
    var comparisonStylePresetID: UUID?
    var comparisonDisplayMode: RecipeComparisonDisplayMode = .sideBySide

    var onArtworkEmitted: ((ProducedArtworkEmission) -> Void)?
    var onImagesProduced: (([GeneratedImage], ImageGenerationParams) -> Void)?
    var onRequireOnboarding: (() -> Void)?
    var onOpenServerManagement: (() -> Void)?
    var onOpenLLMSettings: (() -> Void)?
    var onOpenAIPromptSettings: (() -> Void)?
    var onSaveImportedAsRecipe: ((StylePresetDraft) -> Void)?
    var onStylePresetRenamed: ((UUID, String) -> Void)? {
        get { recipes.onStylePresetRenamed }
        set { recipes.onStylePresetRenamed = newValue }
    }
    var onPendingRecipeDeletionChanged: ((Set<UUID>) -> Void)? {
        get { recipes.onPendingRecipeDeletionChanged }
        set { recipes.onPendingRecipeDeletionChanged = newValue }
    }
    var onStylePresetsPermanentlyDeleted: ((Set<UUID>) -> Void)? {
        get { recipes.onStylePresetsPermanentlyDeleted }
        set { recipes.onStylePresetsPermanentlyDeleted = newValue }
    }

    let settings: SettingsModel
    let imageFiles: any GalleryImageFileStore
    let recipeImageFiles: any GalleryImageFileStore
    let tagCatalog: any TagCatalogQuerying
    /// 独立配方库子域 Model。
    let recipes: RecipeLibraryModel
    /// 独立提示词联想与 AI 魔法润色子域 Model。
    let promptAssistant: PromptAssistantModel
    /// 独立参考图、Vibe 编码缓存与局部重绘/涂鸦画布子域 Model。
    let referenceCanvas: ReferenceAndCanvasModel
    /// 独立非阻塞生成队列与步数进度子域 Model。
    let queue = GenerationQueueModel()
    /// 独立高频 SSE 流式预览子域 Model（隔离 28 步中间帧重绘至画布云雾叶子视图）。
    let liveStream = LiveStreamPreviewModel()
    /// 非 `@Observable` 文本编辑器光标追踪器（供光标感知联想与权重调整按需读取，避免移动光标整树重绘）。
    @ObservationIgnored let promptSelectionTracker = PromptSelectionTracker()
    /// 程序化替换标签后写入 `PromptTextView` 的目标光标字符选区。
    var pendingPromptSelection: Range<Int>?
    private let cooccurrencePack: any CooccurrenceDataPackManaging
    private let parameterStore: GenerationParameterStore
    let backgroundGuard: BackgroundExecutionGuard
    private let recoveryStore: PendingGenerationRecoveryStore
    var previousCompletedPhase: GenerationPhase?
    var previousCompletedDimensions: [(width: Int, height: Int)] = []
    var generationTask: Task<Void, Never>?
    var activeGenerationToken: UUID?
    private var activeRecoveryTaskIDs: Set<String> = []
    private var isApplyingMagicPromptUpdate = false
    private var pendingStageDeletionClearTask: Task<Void, Never>?
    @ObservationIgnored private var lastPersistedParameterSnapshot: GenerationParameterSnapshot?
    @ObservationIgnored private var parameterPersistTask: Task<Void, Never>?
    @ObservationIgnored private let parameterPersistDebounce: Duration
    @ObservationIgnored private let memoryWarningTaskBox = Mutex<Task<Void, Never>?>(nil)

    init(
        settings: SettingsModel,
        imageFiles: any GalleryImageFileStore,
        recipeImageFiles: any GalleryImageFileStore,
        stylePresetStore: StylePresetStore,
        parameterStore: GenerationParameterStore,
        tagCatalog: any TagCatalogQuerying,
        cooccurrencePack: any CooccurrenceDataPackManaging,
        danbooruOnline: (any DanbooruOnlineTagQuerying)?,
        translationCoordinator: PromptTranslationCoordinator,
        backgroundGuard: BackgroundExecutionGuard,
        recoveryStore: PendingGenerationRecoveryStore,
        parameterPersistDebounce: Duration = .milliseconds(300)
    ) {
        self.parameterPersistDebounce = parameterPersistDebounce
        self.settings = settings
        self.imageFiles = imageFiles
        self.recipeImageFiles = recipeImageFiles
        self.tagCatalog = tagCatalog
        self.cooccurrencePack = cooccurrencePack
        let completionOrchestrator = TagCompletionOrchestrator(
            tagCatalog: tagCatalog,
            cooccurrencePack: cooccurrencePack,
            danbooruOnline: danbooruOnline
        )
        self.recipes = RecipeLibraryModel(
            stylePresetStore: stylePresetStore,
            imageFiles: imageFiles,
            recipeImageFiles: recipeImageFiles,
            tagCatalog: tagCatalog
        )
        self.promptAssistant = PromptAssistantModel(
            settings: settings,
            completionOrchestrator: completionOrchestrator,
            translationCoordinator: translationCoordinator
        )
        self.referenceCanvas = ReferenceAndCanvasModel(recipeImageFiles: recipeImageFiles)
        self.parameterStore = parameterStore
        self.backgroundGuard = backgroundGuard
        self.recoveryStore = recoveryStore
        self.parameterPresets = parameterStore.loadPresets()
        let defaultParams = ImageGenerationParams(
            model: .v45Full,
            prompt: "",
            outputFormat: settings.defaultOutputFormat
        )
        if let restoredParameters = parameterStore.loadLastParameters() {
            self.lastPersistedParameterSnapshot = restoredParameters
            self.baseParams = restoredParameters.applying(to: defaultParams)
        } else {
            self.lastPersistedParameterSnapshot = GenerationParameterSnapshot(from: defaultParams)
            self.baseParams = defaultParams
        }
        self.recipes.onInvalidatedPresetIDs = { [weak self] invalidatedIDs in
            guard let self else { return }
            if let activeID = self.activeStylePresetID, invalidatedIDs.contains(activeID) {
                self.activeStylePresetID = nil
            }
            if let comparisonID = self.comparisonStylePresetID, invalidatedIDs.contains(comparisonID) {
                self.comparisonStylePresetID = nil
            }
        }
        self.recipes.currentActiveSelectionProvider = { [weak self] in
            (self?.activeStylePresetID, self?.comparisonStylePresetID)
        }
        self.recipes.onRestoreActiveSelection = { [weak self] previousActiveID, previousComparisonID in
            guard let self else { return }
            if self.activeStylePresetID == nil,
                let previousActiveID,
                let restored = self.recipes.preset(id: previousActiveID),
                !restored.isArchived
            {
                self.activeStylePresetID = previousActiveID
            }
            if self.comparisonStylePresetID == nil,
                let previousComparisonID,
                previousComparisonID != self.activeStylePresetID,
                let restored = self.recipes.preset(id: previousComparisonID),
                !restored.isArchived
            {
                self.comparisonStylePresetID = previousComparisonID
            }
        }
        self.recipes.onPruneRecipeVibeCache = { [weak self] orphans in
            self?.referenceCanvas.pruneRecipeVibeCache(removingFileNames: orphans)
        }
        self.recipes.onActionError = { [weak self] message in
            self?.actionAlertMessage = message
        }
        let warningTask = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(
                named: UIApplication.didReceiveMemoryWarningNotification
            ) {
                guard let self else { break }
                self.handleMemoryWarning()
            }
        }
        memoryWarningTaskBox.withLock { $0 = warningTask }
    }

    deinit {
        let task = memoryWarningTaskBox.withLock { box in
            let current = box
            box = nil
            return current
        }
        task?.cancel()
    }

    /// 响应系统内存警告：释放上一轮历史回退成图与内存态 Vibe 编码缓存，压低驻留内存峰值。
    func handleMemoryWarning() {
        if !phase.isGenerating {
            previousCompletedPhase = nil
            previousCompletedDimensions = []
        }
        referenceCanvas.handleMemoryWarning()
    }

    /// 完整参数聚合读写接口（与测试和外层服务保持兼容）；视图侧优先读取独立非提示词属性，避免逐字输入触发整页观察重绘。
    var params: ImageGenerationParams {
        get {
            var snapshot = baseParams
            snapshot.prompt = positivePrompt
            snapshot.negativePrompt = negativePrompt
            return snapshot
        }
        set {
            if positivePrompt != newValue.prompt {
                positivePrompt = newValue.prompt
            }
            if negativePrompt != newValue.negativePrompt {
                negativePrompt = newValue.negativePrompt
            }
            var stripped = newValue
            stripped.prompt = ""
            stripped.negativePrompt = ""
            if baseParams != stripped {
                baseParams = stripped
            }
            if stripped.seed == nil {
                activeSeedMode = .random
            } else if activeSeedMode == .random {
                activeSeedMode = .locked
            }
        }
    }

    var selectedModel: NovelImageModel {
        get { baseParams.model }
        set { baseParams.model = newValue }
    }

    /// 在模型菜单里选择模型：保留当前的 Medium 强度，并让不支持的开关自动归位。
    func selectModel(_ candidate: NovelImageModel) {
        var target = candidate
        if candidate.supportsEffort, baseParams.model.isV5Medium {
            target = candidate.withEffort(medium: true)
        }
        baseParams.model = target
        if !baseParams.datasetMode.isSupported(by: target) {
            baseParams.datasetMode = .standard
        }
        if !referenceDraft.preciseItems.isEmpty {
            baseParams.directorReferences = referenceDraft.preciseItems
                .prefix(DirectorReference.maxCount)
                .map { $0.toDirectorReference(for: target) }
        }
    }

    var datasetMode: PromptDatasetMode {
        get {
            baseParams.datasetMode.isSupported(by: baseParams.model)
                ? baseParams.datasetMode
                : .standard
        }
        set {
            baseParams.datasetMode = newValue.isSupported(by: baseParams.model) ? newValue : .standard
        }
    }

    var isFurryMode: Bool {
        get { datasetMode == .furry }
        set { datasetMode = newValue ? .furry : (datasetMode == .furry ? .standard : datasetMode) }
    }

    var isMediumEffort: Bool {
        get { baseParams.model.isV5Medium }
        set { baseParams.model = baseParams.model.withEffort(medium: newValue) }
    }

    var selectedResolution: ResolutionPreset {
        get { baseParams.resolution }
        set { baseParams.resolution = newValue }
    }

    var selectedSampleCount: Int {
        baseParams.sampleCount
    }

    var seedMode: SeedMode {
        activeSeedMode
    }

    var fixedSeed: UInt32? {
        get { baseParams.seed }
        set {
            let clamped = newValue.map { min($0, ImageGenerationParams.maxSeed) }
            if baseParams.seed != clamped {
                pendingFreshManualSeed = clamped != nil && clamped != currentStageImageSeed
            }
            baseParams.seed = clamped
            if clamped == nil {
                activeSeedMode = .random
            } else if activeSeedMode == .random {
                activeSeedMode = .locked
            }
        }
    }

    var isSeedLocked: Bool {
        activeSeedMode != .random && baseParams.seed != nil
    }

    /// 当前画布选中成图的有效种子（供一键锁定或切到「固定」时优先带入）。
    var currentStageImageSeed: UInt32? {
        guard let rawSeed = phase.selectedImage?.seed, rawSeed >= 0 else { return nil }
        return UInt32(min(UInt64(rawSeed), UInt64(ImageGenerationParams.maxSeed)))
    }

    var isCurrentStageImageSeedLocked: Bool {
        guard let stageSeed = currentStageImageSeed else { return false }
        return activeSeedMode != .random && baseParams.seed == stageSeed
    }

    func setSeedMode(_ mode: SeedMode) {
        switch mode {
        case .random:
            activeSeedMode = .random
            baseParams.seed = nil
            pendingFreshManualSeed = false
        case .locked, .increment, .decrement:
            if baseParams.seed == nil {
                if let stageSeed = currentStageImageSeed {
                    baseParams.seed = stageSeed
                    pendingFreshManualSeed = false
                } else {
                    baseParams.seed = ImageGenerationParams.randomSeed()
                    pendingFreshManualSeed = true
                }
            }
            activeSeedMode = mode
        }
    }

    func cycleSeedMode() {
        setSeedMode(activeSeedMode.next)
    }

    /// 写入手动输入/粘贴的种子：默认保留当前非随机模式（如递增/递减），也可显式指定目标模式。
    func applyManualSeed(_ seed: UInt32, mode: SeedMode? = nil) {
        let clamped = min(seed, ImageGenerationParams.maxSeed)
        if baseParams.seed != clamped {
            pendingFreshManualSeed = clamped != currentStageImageSeed
        }
        baseParams.seed = clamped
        let resolvedMode = mode ?? (activeSeedMode == .random ? .locked : activeSeedMode)
        activeSeedMode = resolvedMode == .random ? .locked : resolvedMode
    }

    func setSeedModeRandom() {
        setSeedMode(.random)
    }

    /// 切换到固定种子模式：已固定时保持原值；未固定时优先带入画布当前成图种子，无成图则摇一个新合法种子。
    func lockSeed(preferringStageSeed: Bool = true) {
        if baseParams.seed == nil {
            if preferringStageSeed, let stageSeed = currentStageImageSeed {
                baseParams.seed = stageSeed
                pendingFreshManualSeed = false
            } else {
                baseParams.seed = ImageGenerationParams.randomSeed()
                pendingFreshManualSeed = true
            }
        }
        if activeSeedMode == .random {
            activeSeedMode = .locked
        }
    }

    /// 在非随机种子模式下摇一个新的随机基准种子。
    func randomizeFixedSeed() {
        baseParams.seed = ImageGenerationParams.randomSeed()
        pendingFreshManualSeed = true
        if activeSeedMode == .random {
            activeSeedMode = .locked
        }
    }

    /// 针对画布当前选中成图切换「锁定此图种子 / 恢复随机种子」。
    func toggleStageImageSeedLock() {
        guard let stageSeed = currentStageImageSeed else { return }
        if isCurrentStageImageSeedLocked {
            setSeedMode(.random)
        } else {
            applyManualSeed(stageSeed, mode: .locked)
        }
    }

    var qualityToggle: Bool {
        get { baseParams.qualityToggle }
        set { baseParams.qualityToggle = newValue }
    }

    var qualityTagPreset: QualityTagPreset {
        get { baseParams.qualityTagPreset }
        set { baseParams.qualityTagPreset = newValue }
    }

    var ucPreset: UndesiredContentPreset {
        get { baseParams.ucPreset }
        set { baseParams.ucPreset = newValue }
    }

    var outputFormat: ImageOutputFormat {
        baseParams.outputFormat
    }

    var activePromptText: String {
        get {
            switch activePromptSegment {
            case .positive:
                return positivePrompt
            case .negative:
                return negativePrompt
            }
        }
        set {
            switch activePromptSegment {
            case .positive:
                positivePrompt = newValue
            case .negative:
                negativePrompt = newValue
            }
        }
    }

    var isActivePromptEmpty: Bool {
        switch activePromptSegment {
        case .positive:
            return !isPositivePromptNonEmpty
        case .negative:
            return !isNegativePromptNonEmpty
        }
    }

    var steps: Int {
        baseParams.steps
    }

    var estimatedAnlas: Int {
        if let recipeA = activeStylePreset, let recipeB = comparisonStylePreset, recipeA.id != recipeB.id {
            var singleParams = baseParams
            singleParams.sampleCount = 1
            let isOpus = settings.subscription?.isOpus == true
            let isV5QuotaDepleted = settings.subscription?.usage?.isNegative == true
            let costA = AnlasCalculator.estimateSequentialCost(
                for: singleParams,
                isOpus: isOpus,
                uncachedVibeCount: uncachedVibeCountForAnlas(for: recipeA.vibeAttachments),
                activeVibeCount: activeVibeCountForAnlas(for: recipeA.vibeAttachments),
                isV5QuotaDepleted: isV5QuotaDepleted
            )
            let costB = AnlasCalculator.estimateSequentialCost(
                for: singleParams,
                isOpus: isOpus,
                uncachedVibeCount: uncachedVibeCountForAnlas(for: recipeB.vibeAttachments),
                activeVibeCount: activeVibeCountForAnlas(for: recipeB.vibeAttachments),
                isV5QuotaDepleted: isV5QuotaDepleted
            )
            return costA + costB
        }
        return AnlasCalculator.estimateSequentialCost(
            for: baseParams,
            isOpus: settings.subscription?.isOpus == true,
            uncachedVibeCount: uncachedVibeCountForAnlas,
            activeVibeCount: activeVibeCountForAnlas,
            isV5QuotaDepleted: settings.subscription?.usage?.isNegative == true
        )
    }

    var supportsImg2ImgForActiveServer: Bool {
        settings.activeProfile.supportsImg2Img
    }

    var supportsImageToolsForActiveServer: Bool {
        settings.activeProfile.supportsImageTools
    }

    var supportsVibeTransferForActiveContext: Bool {
        settings.activeProfile.supportsVibeTransfer && !baseParams.model.isV5Family
    }

    var supportsDirectorReferencesForActiveContext: Bool {
        settings.activeProfile.supportsDirectorReferences
            && (baseParams.model.supportsPreciseReferences || baseParams.model.isV5Medium)
    }

    var supportsReferenceImagesForActiveServer: Bool {
        supportsImg2ImgForActiveServer
            || supportsVibeTransferForActiveContext
            || supportsDirectorReferencesForActiveContext
    }

    var supportedReferenceModes: [ReferenceMode] {
        var modes: [ReferenceMode] = []
        if supportsVibeTransferForActiveContext {
            modes.append(.vibe)
        }
        if supportsDirectorReferencesForActiveContext {
            modes.append(.character)
        }
        if supportsImg2ImgForActiveServer {
            modes.append(.img2img)
        }
        return modes
    }

    private var effectiveModelForPreciseReferences: NovelImageModel {
        baseParams.model == .v5FullMedium ? .v5Full : baseParams.model
    }

    private var allowsPreciseReferencesForCurrentAction: Bool {
        !(baseParams.model.isV5Family && baseParams.img2img?.maskData != nil)
    }

    private var hasActiveManualVibes: Bool {
        !referenceDraft.vibeItems.isEmpty
            && !baseParams.directorReferences.contains(where: \.isEnabled)
            && !referenceDraft.hasEnabledPreciseReferences
    }

    private var activeVibeCountForAnlas: Int {
        activeVibeCountForAnlas(for: activeStylePreset?.vibeAttachments ?? [])
    }

    private func activeVibeCountForAnlas(for recipeAttachments: [StylePresetVibeAttachment]) -> Int {
        guard supportsVibeTransferForActiveContext else { return 0 }
        if baseParams.directorReferences.contains(where: \.isEnabled) || referenceDraft.hasEnabledPreciseReferences {
            return 0
        }
        if !referenceDraft.vibeItems.isEmpty {
            return min(referenceDraft.vibeItems.count, VibeReference.maxCount)
        }
        if !baseParams.vibeReferences.isEmpty {
            return min(baseParams.vibeReferences.count, VibeReference.maxCount)
        }
        guard baseParams.img2img == nil else { return 0 }
        return min(recipeAttachments.count, VibeReference.maxCount)
    }

    private var uncachedVibeCountForAnlas: Int {
        uncachedVibeCountForAnlas(for: activeStylePreset?.vibeAttachments ?? [])
    }

    private func uncachedVibeCountForAnlas(for recipeAttachments: [StylePresetVibeAttachment]) -> Int {
        referenceCanvas.uncachedVibeCountForAnlas(
            supportsVibeTransfer: supportsVibeTransferForActiveContext,
            baseParams: baseParams,
            recipeAttachments: recipeAttachments
        )
    }

    var currentAspectRatio: Double {
        let (w, h) = baseParams.resolution.dimensions
        guard h > 0 else { return 2.0 / 3.0 }
        return Double(w) / Double(h)
    }

    var selectedImageDimensions: (width: Int, height: Int) {
        let selectedIndex = phase.selectedPageIndex
        if phase.selectedImage != nil,
            completedImageDimensions.indices.contains(selectedIndex)
        {
            return completedImageDimensions[selectedIndex]
        }
        return baseParams.resolution.dimensions
    }

    var displayedStageAspectRatio: Double {
        let selectedIndex = phase.selectedPageIndex
        if errorState == nil,
            phase.selectedImage != nil,
            completedImageDimensions.indices.contains(selectedIndex)
        {
            let dims = completedImageDimensions[selectedIndex]
            if dims.height > 0 {
                return Double(dims.width) / Double(dims.height)
            }
        }
        return currentAspectRatio
    }

    var activeStylePreset: StylePreset? {
        guard let activeStylePresetID else { return nil }
        return stylePresets.first { $0.id == activeStylePresetID }
    }

    var comparisonStylePreset: StylePreset? {
        guard let comparisonStylePresetID, comparisonStylePresetID != activeStylePresetID else {
            return nil
        }
        return stylePresets.first { $0.id == comparisonStylePresetID && !$0.isArchived }
    }

    /// 是否已同时选中互异的两套可用配方，点击生成时将以同提示词 + 同种子并发出图对比。
    var isStyleComparisonActive: Bool {
        activeStylePreset != nil && comparisonStylePreset != nil
    }

    /// 当前是否存在至少两套未归档配方可供开启双配方对比。
    var canUseStyleComparison: Bool {
        recipes.canUseStyleComparison
    }

    var activeStylePresetThumbnailFileName: String? {
        activeStylePreset?.thumbnailFileName
    }

    var canStartGeneration: Bool {
        if isPositivePromptNonEmpty {
            return true
        }
        for preset in [activeStylePreset, comparisonStylePreset].compactMap(\.self) {
            if preset.hasPositivePrompt {
                return true
            }
            if supportsVibeTransferForActiveContext,
                preset.hasVibeAttachments,
                baseParams.img2img == nil,
                !baseParams.directorReferences.contains(where: \.isEnabled),
                !referenceDraft.hasEnabledPreciseReferences
            {
                return true
            }
        }
        if settings.activeProfile.apiStyle != .openAIImages,
            baseParams.characterPrompts.contains(where: {
                $0.isEnabled && !$0.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            })
        {
            return true
        }
        if supportsImg2ImgForActiveServer && baseParams.img2img != nil {
            return true
        }
        return false
    }

    var activeAspectRatio: GenerateAspectRatio? {
        GenerateAspectRatio.from(baseParams.resolution)
    }

    var activeSizeTier: GenerateSizeTier? {
        GenerateSizeTier.from(baseParams.resolution)
    }

    var hasActiveImg2Img: Bool {
        supportsImg2ImgForActiveServer && baseParams.img2img != nil
    }

    var activeImg2ImgThumbnailData: Data? {
        supportsImg2ImgForActiveServer ? baseParams.img2img?.sourceImageData : nil
    }

    var activeReferenceCount: Int {
        if supportsDirectorReferencesForActiveContext && allowsPreciseReferencesForCurrentAction {
            let targetModel = effectiveModelForPreciseReferences
            if !referenceDraft.preciseItems.isEmpty {
                let count = referenceDraft.preciseItems.filter { item in
                    item.isEnabled
                        && item.toDirectorReference(for: targetModel).kind.resolved(for: targetModel) != nil
                }.count
                if count > 0 {
                    return min(count, DirectorReference.maxCount)
                }
            }
            let paramCount = baseParams.directorReferences.filter { ref in
                ref.isEnabled && ref.kind.resolved(for: targetModel) != nil
            }.count
            if paramCount > 0 {
                return min(paramCount, DirectorReference.maxCount)
            }
        }
        if supportsVibeTransferForActiveContext {
            if !referenceDraft.vibeItems.isEmpty {
                return referenceDraft.vibeItems.count
            }
            if !baseParams.vibeReferences.isEmpty {
                return baseParams.vibeReferences.count
            }
        }
        return 0
    }

    var hasActiveReferenceImages: Bool {
        activeReferenceCount > 0
    }

    var activeReferenceThumbnailData: Data? {
        if supportsDirectorReferencesForActiveContext && allowsPreciseReferencesForCurrentAction {
            let targetModel = effectiveModelForPreciseReferences
            if let first = referenceDraft.preciseItems.first(where: { item in
                item.isEnabled
                    && item.toDirectorReference(for: targetModel).kind.resolved(for: targetModel) != nil
            }) {
                return first.sourceImageData
            }
            if let firstParam = baseParams.directorReferences.first(where: { ref in
                ref.isEnabled && ref.kind.resolved(for: targetModel) != nil
            }) {
                return firstParam.imageData
            }
        }
        if supportsVibeTransferForActiveContext,
            let first = referenceDraft.vibeItems.first
        {
            return first.previewImageData
        }
        return nil
    }

    var activeCharacterCount: Int {
        baseParams.characterPrompts.count
    }

    /// 统计输入卡片上方悬浮附件条展示的状态芯片（已选画风配方、非随机锁定种子、参考图、多角色、以图生图与 V5 透明背景）。
    var hasAnyFloatingAttachment: Bool {
        activeStylePreset != nil
            || seedMode != .random
            || hasActiveImg2Img
            || hasActiveReferenceImages
            || activeCharacterCount > 0
            || hasActiveTransparentBackground
    }

    var hasActiveTransparentBackground: Bool {
        baseParams.model.supportsTransparentBackground && baseParams.transparentBackground
    }

    var parametersSummaryText: String {
        let stepCount = baseParams.model.isV5Medium ? 14 : baseParams.steps
        let cfgText = baseParams.scale.formatted(.number.precision(.fractionLength(1)))
        return "\(stepCount)\(String(localized: "步")) · \(cfgText)"
    }

    /// 判断采样、批次与模型高级控制参数是否偏离默认值，用于驱动底栏独立「参数」按钮的激活态指示。
    var hasCustomSamplingParameters: Bool {
        if baseParams.sampleCount > 1 {
            return true
        }
        if abs(baseParams.scale - 5.0) >= 0.05 {
            return true
        }
        if baseParams.model.supportsEffort && isMediumEffort {
            return true
        }
        if !baseParams.model.isV5Medium {
            if baseParams.steps != 28
                || baseParams.sampler != .eulerAncestral
                || baseParams.cfgRescale > 0.001
            {
                return true
            }
        }
        if baseParams.model.supportsTransparentBackground && baseParams.transparentBackground {
            return true
        }
        if baseParams.model.supportsAutoTextRendering && !baseParams.autoTextRendering {
            return true
        }
        if baseParams.qualityTagPreset.resolved(for: baseParams.model) != .standard {
            return true
        }
        if !baseParams.model.isV5Medium && baseParams.ucPreset != .heavy {
            return true
        }
        if !baseParams.model.isV5Family {
            if baseParams.noiseSchedule != .karras
                || baseParams.dynamicThresholding
                || baseParams.skipCfgAboveSigma != nil
            {
                return true
            }
        }
        return false
    }

    /// 当前模型的基础提示词有效上下文 Token 上限（V4.5: 512 / V5 Curated: 703 / V5 Full: 1471）。
    var effectivePromptTokenLimit: Int {
        baseParams.model.estimatedMaxPromptTokens
    }

    /// 估算当前编辑分段（正向或负向）实际组装后的 Token 数，与请求发送口径一致。
    var estimatedActivePromptTokens: Int {
        var snapshot = baseParams
        snapshot.prompt = positivePrompt
        snapshot.negativePrompt = negativePrompt
        if let preset = activeStylePreset {
            snapshot.prompt = PromptTagHelper.mergePrompts(snapshot.prompt, with: preset.positivePrompt)
            if !preset.negativePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                snapshot.negativePrompt = PromptTagHelper.mergePrompts(
                    snapshot.negativePrompt,
                    with: preset.negativePrompt,
                    placingAdditionFirst: false
                )
            }
        }
        switch activePromptSegment {
        case .positive:
            return PromptTokenEstimator.estimateEffectivePositiveTokens(for: snapshot)
        case .negative:
            return PromptTokenEstimator.estimateEffectiveNegativeTokens(for: snapshot)
        }
    }

    /// 当主提示词包含官方行内 `|` 多角色语法且尚未配置结构化角色时，返回可一键拆分的结果。
    var inlineCharacterPromptParseResult: InlineCharacterPromptParser.ParsedInlinePrompt? {
        guard settings.activeProfile.apiStyle != .openAIImages,
            baseParams.characterPrompts.isEmpty
        else {
            return nil
        }
        return InlineCharacterPromptParser.parse(positivePrompt)
    }

    /// 一键将主提示词中的行内 `|` 多角色语法拆分为基础提示词与结构化多角色卡片。
    @discardableResult
    func convertInlineCharactersToStructured() -> Bool {
        guard let parsed = InlineCharacterPromptParser.parse(positivePrompt) else {
            return false
        }
        var draft = MultiCharacterDraft(
            characters: baseParams.characterPrompts,
            autoPositions: baseParams.autoCharacterPositions,
            model: baseParams.model
        )
        draft.importInlineCharacters(parsed.characterPrompts)
        positivePrompt = parsed.basePrompt
        baseParams.characterPrompts = draft.characters
        return true
    }

    private func updatePromptPresenceFlags() {
        let nextPositive = !positivePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if isPositivePromptNonEmpty != nextPositive {
            isPositivePromptNonEmpty = nextPositive
        }
        let nextNegative = !negativePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if isNegativePromptNonEmpty != nextNegative {
            isNegativePromptNonEmpty = nextNegative
        }
    }

    func selectAspectRatio(_ ratio: GenerateAspectRatio) {
        if ratio.supportsSizeTiers {
            let tier = activeSizeTier ?? .normal
            params.resolution = tier.preset(for: ratio)
        } else {
            params.resolution = GenerateSizeTier.normal.preset(for: ratio)
        }
    }

    func selectSizeTier(_ tier: GenerateSizeTier) {
        let baseRatio: GenerateAspectRatio
        if let current = activeAspectRatio, current.supportsSizeTiers {
            baseRatio = current
        } else {
            baseRatio = .portrait
        }
        params.resolution = tier.preset(for: baseRatio)
    }

    /// 一键互换当前画布的宽高（标准横竖预设对应互换，自定义尺寸直接对调宽与高）。
    func swapResolutionDimensions() {
        switch params.resolution {
        case .smallPortrait:
            params.resolution = .smallLandscape
        case .smallLandscape:
            params.resolution = .smallPortrait
        case .normalPortrait:
            params.resolution = .normalLandscape
        case .normalLandscape:
            params.resolution = .normalPortrait
        case .largePortrait:
            params.resolution = .largeLandscape
        case .largeLandscape:
            params.resolution = .largePortrait
        case .wallpaperPortrait:
            params.resolution = .wallpaperLandscape
        case .wallpaperLandscape:
            params.resolution = .wallpaperPortrait
        case .custom(let width, let height) where width != height:
            params.resolution = .custom(width: height, height: width)
        default:
            break
        }
    }

    func openCustomResolutionParameters() {
        if case .custom = params.resolution {
        } else {
            let dims = params.resolution.dimensions
            params.resolution = .custom(width: dims.width, height: dims.height)
        }
        activeSheet = .customResolution
    }

    func openSeedParameters() {
        if seedMode == .random {
            lockSeed()
        }
        activeSheet = .seedEditor
    }

    func selectSampleCount(_ count: Int) {
        params.sampleCount = min(max(count, 1), 4)
    }

    func selectServer(_ id: UUID) {
        guard !phase.isGenerating else { return }
        settings.selectServer(id)
        dismissError()
        if settings.supportsSubscriptionForActiveProfile && settings.hasConfiguredActiveToken {
            Task {
                await settings.refreshSubscription(silent: !settings.isOfficialSelected)
            }
        }
    }

    func openReferences(initialMode: ReferenceMode) {
        let allowed = supportedReferenceModes
        guard !allowed.isEmpty else {
            actionAlertMessage = String(localized: "当前服务不支持参考图")
            return
        }
        referenceDraft.mode = allowed.contains(initialMode) ? initialMode : allowed[0]
        activeSheet = .references
    }

    /// 将选入的归一化图片预填至参考图草稿并打开半屏参考图面板。
    func stagePickedReferenceImage(
        _ normalizedData: Data,
        mode: ReferenceMode? = nil,
        preciseCategory: DirectorReference.BaseCategory = .characterAndStyle
    ) {
        let allowed = supportedReferenceModes
        guard !allowed.isEmpty else {
            actionAlertMessage = String(localized: "当前服务不支持参考图")
            return
        }
        let requestedMode = mode ?? referenceDraft.mode
        let targetMode = allowed.contains(requestedMode) ? requestedMode : allowed[0]
        var nextDraft = referenceDraft
        nextDraft.mode = targetMode
        switch targetMode {
        case .vibe:
            if nextDraft.vibeItems.count < StylePresetDraft.maxVibeAttachmentCount {
                nextDraft.vibeItems.append(VibeSourceItem(sourceImageData: normalizedData))
            } else if !nextDraft.vibeItems.isEmpty {
                nextDraft.vibeItems[nextDraft.vibeItems.count - 1] = VibeSourceItem(
                    sourceImageData: normalizedData
                )
            }
        case .character:
            let item = PreciseReferenceItem(
                sourceImageData: normalizedData,
                category: preciseCategory
            )
            if nextDraft.preciseItems.count < DirectorReference.maxCount {
                nextDraft.preciseItems.append(item)
            } else if !nextDraft.preciseItems.isEmpty {
                nextDraft.preciseItems[nextDraft.preciseItems.count - 1] = item
            }
            nextDraft.vibeItems = []
        case .img2img:
            nextDraft.img2imgSourceData = normalizedData
            nextDraft.img2imgMaskData = nil
        }
        applyReferenceDraft(nextDraft)
        activeSheet = .references
    }

    /// 用参考图复刻同款画风：优先挂载风格参考（V4.5 Vibe / V5 精准画风参考），默认不自动混入原图画师词；
    /// 仅当用户显式开启 `includeArtistTags` 时，才将原图提取出的画师标签前置并入当前正向提示词。
    func replicateStyleFromReferenceImage(
        _ imageData: Data,
        mode: ReferenceMode? = nil,
        sourcePrompt: String?,
        includeArtistTags: Bool
    ) {
        let preferredMode: ReferenceMode =
            if let mode {
                mode
            } else if supportsVibeTransferForActiveContext {
                .vibe
            } else if supportsDirectorReferencesForActiveContext {
                .character
            } else {
                .img2img
            }
        let preciseCategory: DirectorReference.BaseCategory = (mode == nil) ? .style : .characterAndStyle
        stagePickedReferenceImage(imageData, mode: preferredMode, preciseCategory: preciseCategory)

        guard includeArtistTags, let sourcePrompt else { return }
        let artistTags = PromptTagHelper.extractArtistTags(from: sourcePrompt)
        guard !artistTags.isEmpty else { return }
        positivePrompt = PromptTagHelper.mergePrompts(
            positivePrompt,
            with: artistTags.joined(separator: ", "),
            placingAdditionFirst: true
        )
    }

    /// 将导入的官方 `reference_images.zip` 条目追加至精准参考列表（上限 16 张）并生效。
    func importPreciseReferenceDocument(_ document: PreciseReferenceDocument) {
        guard supportsDirectorReferencesForActiveContext else {
            actionAlertMessage = String(localized: "当前服务不支持精准参考")
            return
        }
        var nextDraft = referenceDraft
        nextDraft.mode = .character
        let remaining = max(0, DirectorReference.maxCount - nextDraft.preciseItems.count)
        guard remaining > 0 else {
            actionAlertMessage = String(localized: "精准参考图已达 16 张上限")
            return
        }
        let imported = document.entries.prefix(remaining).map(PreciseReferenceItem.fromDocumentEntry)
        nextDraft.preciseItems.append(contentsOf: imported)
        nextDraft.vibeItems = []
        applyReferenceDraft(nextDraft)
    }

    /// 将剪贴板文本追加到当前编辑的提示词分段。
    @discardableResult
    func pastePromptText(_ pastedText: String) -> Bool {
        let trimmed = pastedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        commitTagDraft()
        let current = activePromptText.trimmingCharacters(in: .whitespacesAndNewlines)
        if current.isEmpty {
            activePromptText = trimmed
        } else if current.hasSuffix(",") || current.hasSuffix("，") {
            activePromptText = "\(current) \(trimmed)"
        } else {
            activePromptText = "\(current), \(trimmed)"
        }
        return true
    }

    func clearReferenceImages() {
        referenceCanvas.clearReferenceItemsOnly()
        params.vibeReferences = []
        params.normalizeVibeStrength = false
        params.directorReferences = []
    }

    func clearImg2Img() {
        params.img2img = nil
        referenceCanvas.clearImg2ImgAndInpaintContextOnly()
    }

    func clearCharacters() {
        params.characterPrompts = []
    }

    func selectStylePreset(_ id: UUID?) {
        if let id,
            let target = stylePresets.first(where: { $0.id == id }),
            target.isArchived
        {
            return
        }
        activeStylePresetID = id
        if id != nil, comparisonStylePresetID == id {
            comparisonStylePresetID = nil
        }
    }

    func clearStylePreset() {
        activeStylePresetID = nil
        comparisonStylePresetID = nil
    }

    func saveStylePreset(_ preset: StylePreset, activate: Bool = false) {
        recipes.saveStylePreset(preset)
        if activate && !preset.isArchived {
            activeStylePresetID = preset.id
        }
    }

    /// 调整配方的自定义排列顺序并立即持久化至 `StylePresetStore`（供整理态 `.onMove` 拖拽调序调用）。
    func moveStylePresets(
        currentVisibleOrder: [UUID]? = nil,
        fromOffsets source: IndexSet,
        toOffset destination: Int
    ) {
        recipes.moveStylePresets(
            currentVisibleOrder: currentVisibleOrder,
            fromOffsets: source,
            toOffset: destination
        )
    }

    /// 统一保存画风配方草稿：将新选取的示例图与 Vibe 参考图写入独立 `recipeImageFiles` 目录，并在编辑替换后清理孤立文件。
    @discardableResult
    func saveStylePreset(draft: StylePresetDraft, activate: Bool? = nil) -> StylePreset? {
        guard let preset = recipes.saveStylePreset(draft: draft) else {
            return nil
        }
        if (activate ?? draft.activateAfterSave) && !preset.isArchived {
            activeStylePresetID = preset.id
        }
        return preset
    }

    func deleteStylePreset(id: UUID) {
        recipes.deleteStylePreset(id: id)
    }

    /// 可撤销删除一个或多个配方：立即从列表移除并保存索引，暂留磁盘图片文件直至撤销窗口到期或显式提交。
    func deleteStylePresetsWithUndo(
        ids: Set<UUID>,
        autoCommitDelay: Duration? = .seconds(5)
    ) {
        recipes.deleteStylePresetsWithUndo(
            ids: ids,
            previousActiveStylePresetID: activeStylePresetID,
            previousComparisonStylePresetID: comparisonStylePresetID,
            autoCommitDelay: autoCommitDelay
        )
    }

    /// 撤销最近一次配方删除：按原顺序精确恢复配方与激活态，关联封面与 Vibe 文件完好保留。
    @discardableResult
    func undoPendingRecipeDeletion() -> Bool {
        recipes.undoPendingRecipeDeletion()
    }

    /// 提交待撤销的配方删除，正式清理不再被引用的封面图、Vibe 磁盘文件及图库配方归属标签（不影响已生成图片）。
    func commitPendingRecipeDeletion() {
        recipes.commitPendingRecipeDeletion()
    }

    func resolvedParamsForGeneration() -> ImageGenerationParams {
        resolvedParamsForGeneration(applying: activeStylePreset)
    }

    func resolvedParamsForGeneration(applying preset: StylePreset?) -> ImageGenerationParams {
        var snapshot = params
        if let preset {
            snapshot.prompt = PromptTagHelper.mergePrompts(snapshot.prompt, with: preset.positivePrompt)
            if !preset.negativePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                snapshot.negativePrompt = PromptTagHelper.mergePrompts(
                    snapshot.negativePrompt,
                    with: preset.negativePrompt,
                    placingAdditionFirst: false
                )
            }
        }
        return snapshot
    }

    var errorMessage: String? {
        errorState?.message
    }

    var lastErrorWasInsufficientCredits: Bool {
        errorState?.isInsufficientCredits ?? false
    }

    func dismissError() {
        errorState = nil
    }

    func presentActionAlert(_ message: String) {
        actionAlertMessage = message
    }

    func dismissActionAlert() {
        actionAlertMessage = nil
    }

    func requestPostLightboxAction(_ action: PostLightboxAction) {
        pendingPostLightboxAction = action
        isLightboxPresented = false
    }

    func openInpaintSession() {
        let sourceData =
            activeFocusedInpaintContext?.originalSourceData
            ?? phase.selectedImage?.data
            ?? params.img2img?.sourceImageData
        guard let sourceData, !sourceData.isEmpty else {
            return
        }
        activeInpaintSession = InpaintSessionPayload(sourceImageData: sourceData)
    }

    func performPendingPostLightboxAction() {
        guard let action = pendingPostLightboxAction else { return }
        pendingPostLightboxAction = nil
        switch action {
        case .openRefine:
            activeSheet = .refine
        case .openEnhance:
            activeSheet = .enhance
        case .openInpaint:
            openInpaintSession()
        case .openSketchCanvas:
            openSketchCanvasForSelectedImage()
        case .generateVariations:
            generateVariationsForSelectedImage()
        }
    }

    /// 打开基于原生 `PencilKit` 的新建空白涂鸦或成图涂鸦/扩图画布。
    func openSketchCanvas(
        sourceImageData: Data? = nil,
        initialMode: SketchCanvasMode = .sketch
    ) {
        guard supportsImg2ImgForActiveServer else { return }
        activeSketchSession = SketchSessionPayload(
            sourceImageData: sourceImageData,
            initialMode: sourceImageData == nil ? .sketch : initialMode
        )
    }

    /// 载入当前选中成图（或已有图生图底图）进入涂鸦与画布外扩编辑器。
    func openSketchCanvasForSelectedImage(initialMode: SketchCanvasMode = .sketch) {
        let sourceData =
            phase.selectedImage?.data
            ?? referenceDraft.img2imgSourceData
            ?? params.img2img?.sourceImageData
        openSketchCanvas(sourceImageData: sourceData, initialMode: initialMode)
    }

    /// 将涂鸦草图或画布外扩结果接入 `img2img` / `infill` 状态并自动对齐目标尺寸。
    func applySketchCanvasResult(
        imageData: Data,
        maskData: Data?,
        dimensions: (width: Int, height: Int)
    ) {
        inpaintMaskState = InpaintMaskState()
        activeFocusedInpaintContext = nil
        let targetResolution = ResolutionPreset.matching(width: dimensions.width, height: dimensions.height)
        params.resolution = targetResolution

        let defaultStrength = maskData != nil ? 0.85 : 0.70
        let strength = referenceDraft.img2imgSourceData == nil ? defaultStrength : referenceDraft.img2imgStrength
        if maskData != nil {
            params.vibeReferences = []
            referenceDraft.vibeItems = []
            referenceDraft.normalizeVibeStrength = false
            params.normalizeVibeStrength = false
        }
        params.img2img = Img2ImgParameters(
            sourceImageData: imageData,
            maskData: maskData,
            strength: strength,
            noise: maskData == nil ? referenceDraft.img2imgNoise : 0.0,
            colorCorrect: referenceDraft.img2imgColorCorrect
        )
        referenceDraft.mode = .img2img
        referenceDraft.img2imgSourceData = imageData
        referenceDraft.img2imgMaskData = maskData
        referenceDraft.img2imgStrength = strength
    }

    func selectStagePage(at index: Int) {
        switch phase {
        case .idle:
            return
        case .generating(var batch):
            guard (0..<batch.totalCount).contains(index), batch.selectedIndex != index else {
                return
            }
            batch.selectedIndex = index
            phase = .generating(batch)
        case .completed(let images, let currentIndex):
            guard images.indices.contains(index), currentIndex != index else {
                return
            }
            phase = .completed(images: images, selectedIndex: index)
        case .completedComparison(let result, let currentIndex):
            guard (0..<2).contains(index), currentIndex != index else {
                return
            }
            phase = .completedComparison(result: result, selectedIndex: index)
        }
    }

    func selectCompletedImage(at index: Int) {
        selectStagePage(at: index)
    }

    func cycleCompletedImage() {
        switch phase {
        case .completed(let images, let selectedIndex) where images.count > 1:
            let next = (selectedIndex + 1) % images.count
            phase = .completed(images: images, selectedIndex: next)
        case .completedComparison(let result, let selectedIndex):
            phase = .completedComparison(result: result, selectedIndex: selectedIndex == 0 ? 1 : 0)
        default:
            return
        }
    }

    /// 从当前已完成批次（或生成中已产出数组）移除指定下标图片并同步修正 `selectedIndex` 与 `completedImageDimensions`；
    /// 若删空则关闭灯箱并回到 `.idle`（同步清理 `previousCompletedPhase`）。
    func removeCompletedImage(at index: Int) {
        switch phase {
        case .idle:
            return
        case .completed(var images, let selectedIndex):
            guard images.indices.contains(index) else { return }
            images.remove(at: index)
            if completedImageDimensions.indices.contains(index) {
                completedImageDimensions.remove(at: index)
            }
            if images.isEmpty {
                completedImageDimensions = []
                previousCompletedPhase = nil
                previousCompletedDimensions = []
                isLightboxPresented = false
                phase = .idle
                return
            }
            let nextSelectedIndex: Int =
                if selectedIndex > index {
                    selectedIndex - 1
                } else {
                    min(selectedIndex, images.count - 1)
                }
            let nextPhase = GenerationPhase.completed(images: images, selectedIndex: nextSelectedIndex)
            previousCompletedPhase = nextPhase
            previousCompletedDimensions = completedImageDimensions
            phase = nextPhase
        case .completedComparison(let result, _):
            var images = result.images
            guard images.indices.contains(index) else { return }
            images.remove(at: index)
            if completedImageDimensions.indices.contains(index) {
                completedImageDimensions.remove(at: index)
            }
            if images.isEmpty {
                completedImageDimensions = []
                previousCompletedPhase = nil
                previousCompletedDimensions = []
                isLightboxPresented = false
                phase = .idle
                return
            }
            let nextPhase = GenerationPhase.completed(images: images, selectedIndex: 0)
            previousCompletedPhase = nextPhase
            previousCompletedDimensions = completedImageDimensions
            phase = nextPhase
        case .generating(var batch):
            guard batch.completedImages.indices.contains(index) else { return }
            batch.completedImages.remove(at: index)
            if completedImageDimensions.indices.contains(index) {
                completedImageDimensions.remove(at: index)
            }
            batch.totalCount = max(1, batch.totalCount - 1)
            if batch.completedImages.isEmpty {
                isLightboxPresented = false
                let shifted = batch.selectedIndex > index ? batch.selectedIndex - 1 : batch.selectedIndex
                batch.selectedIndex = min(max(shifted, 0), batch.totalCount - 1)
            } else {
                let nextSelected: Int =
                    if batch.selectedIndex > index {
                        batch.selectedIndex - 1
                    } else if batch.selectedIndex == index {
                        min(batch.selectedIndex, batch.completedImages.count - 1)
                    } else {
                        batch.selectedIndex
                    }
                batch.selectedIndex = min(max(nextSelected, 0), batch.totalCount - 1)
            }
            phase = .generating(batch)
        }
    }

    /// 记录从画布/灯箱刚删除的成图，使单图删空自动关闭灯箱后依然能在主画布上呈现 5 秒可撤销入口。
    func recordStageImageDeletion(
        image: GeneratedImage,
        index: Int,
        hadGalleryRecord: Bool,
        autoClearDelay: Duration? = .seconds(5)
    ) {
        pendingStageDeletionClearTask?.cancel()
        pendingStageImageDeletion = PendingStageImageDeletion(
            image: image,
            index: index,
            galleryRecordID: image.galleryRecordID,
            hadGalleryRecord: hadGalleryRecord
        )
        if let autoClearDelay {
            pendingStageDeletionClearTask = Task { [weak self] in
                try? await Task.sleep(for: autoClearDelay)
                guard !Task.isCancelled, let self else { return }
                self.pendingStageImageDeletion = nil
                self.pendingStageDeletionClearTask = nil
            }
        }
    }

    /// 撤销最近一次画布/灯箱删图：同时恢复图库记录（若存在）与画布位置。
    @discardableResult
    func undoPendingStageImageDeletion(gallery: GalleryModel?) -> Bool {
        guard let deleted = pendingStageImageDeletion else { return false }
        pendingStageDeletionClearTask?.cancel()
        pendingStageDeletionClearTask = nil
        pendingStageImageDeletion = nil

        if deleted.hadGalleryRecord {
            _ = gallery?.undoPendingDeletion()
        } else if let recordID = deleted.galleryRecordID, let gallery {
            let stillInFlight = gallery.uncancelPendingIngest(recordID: recordID)
            if !stillInFlight && gallery.record(for: recordID) == nil {
                let dims = DataImageView.pixelDimensions(from: deleted.image.data) ?? baseParams.resolution.dimensions
                emitProducedImages(
                    [deleted.image],
                    usedParams: params,
                    stylePresetID: activeStylePreset?.id,
                    stylePresetName: activeStylePreset?.name,
                    stylePresetPrompt: activeStylePreset?.positivePrompt,
                    resolvedDimensions: [dims]
                )
            }
        }
        restoreCompletedImage(deleted.image, at: deleted.index)
        return true
    }

    /// 手动关闭或提交最近一次画布/灯箱删图撤销横幅。
    func dismissPendingStageImageDeletion(gallery: GalleryModel?) {
        pendingStageDeletionClearTask?.cancel()
        pendingStageDeletionClearTask = nil
        pendingStageImageDeletion = nil
        gallery?.commitPendingDeletion()
    }

    /// 将刚从画布灯箱移除的成图按原位置插回当前阶段并重新聚焦（供灯箱删除撤销联动使用）。
    func restoreCompletedImage(_ image: GeneratedImage, at index: Int) {
        let dims = DataImageView.pixelDimensions(from: image.data) ?? baseParams.resolution.dimensions
        switch phase {
        case .idle:
            completedImageDimensions = [dims]
            let restored = GenerationPhase.completed(images: [image], selectedIndex: 0)
            previousCompletedPhase = restored
            previousCompletedDimensions = [dims]
            phase = restored
        case .completed(var images, _):
            let targetIndex = min(max(0, index), images.count)
            images.insert(image, at: targetIndex)
            let dimIndex = min(targetIndex, completedImageDimensions.count)
            completedImageDimensions.insert(dims, at: dimIndex)
            let restored = GenerationPhase.completed(images: images, selectedIndex: targetIndex)
            previousCompletedPhase = restored
            previousCompletedDimensions = completedImageDimensions
            phase = restored
        case .completedComparison(let result, _):
            var images = result.images
            let targetIndex = min(max(0, index), images.count)
            images.insert(image, at: targetIndex)
            let dimIndex = min(targetIndex, completedImageDimensions.count)
            completedImageDimensions.insert(dims, at: dimIndex)
            let restored = GenerationPhase.completed(images: images, selectedIndex: targetIndex)
            previousCompletedPhase = restored
            previousCompletedDimensions = completedImageDimensions
            phase = restored
        case .generating(var batch):
            let targetIndex = min(max(0, index), batch.completedImages.count)
            batch.completedImages.insert(image, at: targetIndex)
            let dimIndex = min(targetIndex, completedImageDimensions.count)
            completedImageDimensions.insert(dims, at: dimIndex)
            batch.totalCount = max(batch.totalCount + 1, batch.completedImages.count)
            batch.selectedIndex = targetIndex
            phase = .generating(batch)
        }
    }

    func startGeneration() {
        enqueueAndStartGeneration()
    }

    func stopGeneration() {
        stopAllQueuedAndActiveGeneration()
    }

    /// 将参数快照应用到当前工作台，保留提示词、多角色、种子、参考图与画风配方，并按需调整精准参考对目标模型的映射。
    func applyParameterSnapshot(_ snapshot: GenerationParameterSnapshot) {
        var next = snapshot.applying(to: baseParams)
        if !referenceDraft.preciseItems.isEmpty {
            next.directorReferences = referenceDraft.preciseItems
                .prefix(DirectorReference.maxCount)
                .map { $0.toDirectorReference(for: next.model) }
        }
        baseParams = next
    }

    func replaceParameterPresets(_ presets: [GenerationParameterPreset]) {
        parameterPresets = presets
        parameterStore.savePresets(presets)
    }

    private func persistLastParametersIfNeeded() {
        let snapshot = GenerationParameterSnapshot(from: baseParams)
        guard snapshot != lastPersistedParameterSnapshot else { return }
        guard parameterPersistDebounce > .zero else {
            flushPendingParameterPersistence()
            return
        }
        // 300ms 防抖写入 UserDefaults，避免拖动步数/引导系数滑杆时 120Hz 同步编码落盘
        parameterPersistTask?.cancel()
        let debounce = parameterPersistDebounce
        parameterPersistTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: debounce)
            } catch {
                return
            }
            self?.flushPendingParameterPersistence()
        }
    }

    /// 立即落盘尚未写入的参数快照（退入后台、发起生图或测试断言前调用）。
    func flushPendingParameterPersistence() {
        parameterPersistTask?.cancel()
        parameterPersistTask = nil
        let snapshot = GenerationParameterSnapshot(from: baseParams)
        guard snapshot != lastPersistedParameterSnapshot else { return }
        lastPersistedParameterSnapshot = snapshot
        parameterStore.saveLastParameters(snapshot)
    }

    func resetParameters() {
        let preservedPrompt = params.prompt
        let preservedNegative = params.negativePrompt
        let preservedCharacters = params.characterPrompts
        pendingFreshManualSeed = false
        referenceCanvas.resetAll()
        params = ImageGenerationParams(
            model: .v45Full,
            prompt: preservedPrompt,
            negativePrompt: preservedNegative,
            outputFormat: settings.defaultOutputFormat,
            characterPrompts: preservedCharacters
        )
        flushPendingParameterPersistence()
    }

    func applyGallerySnapshot(_ snapshot: GalleryGenerationSnapshot) {
        activeStylePresetID = nil
        comparisonStylePresetID = nil
        pendingFreshManualSeed = false
        params = snapshot.toImageGenerationParams(outputFormat: settings.defaultOutputFormat)
        if baseParams.seed != nil {
            activeSeedMode = .locked
        }
        referenceCanvas.resetAll()
        activePromptSegment = .positive
        activeSheet = nil
    }

    func applyImportedMetadata(_ metadata: NovelImageMetadata, includeArtistTags: Bool = true) {
        activeStylePresetID = nil
        comparisonStylePresetID = nil
        pendingFreshManualSeed = false
        var importedParams = metadata.toImageGenerationParams(outputFormat: settings.defaultOutputFormat)
        if !includeArtistTags {
            importedParams.prompt = PromptTagHelper.strippingArtistTags(from: importedParams.prompt)
        }
        params = importedParams
        if baseParams.seed != nil {
            activeSeedMode = .locked
        }
        var nextDraft = ReferenceDraft()
        if !metadata.vibeReferences.isEmpty,
            settings.activeProfile.supportsVibeTransfer,
            !metadata.model.isV5Family
        {
            nextDraft.mode = .vibe
            nextDraft.normalizeVibeStrength = metadata.normalizeVibeStrength
            nextDraft.vibeItems = metadata.vibeReferences.prefix(VibeReference.maxCount).enumerated().map { idx, ref in
                VibeSourceItem.fromEmbeddedVibeReference(ref, model: metadata.model, index: idx)
            }
        } else {
            params.vibeReferences = []
            params.normalizeVibeStrength = false
        }
        referenceDraft = nextDraft
        inpaintMaskState = InpaintMaskState()
        activeFocusedInpaintContext = nil
        activePromptSegment = .positive
        activeSheet = nil
    }

    func loadExternalImageForRefine(
        data: Data,
        format: ImageOutputFormat?,
        snapshot: GalleryGenerationSnapshot?,
        openRefineSheet: Bool = true
    ) {
        if let snapshot {
            activeStylePresetID = nil
            comparisonStylePresetID = nil
            pendingFreshManualSeed = false
            params = snapshot.toImageGenerationParams(outputFormat: settings.defaultOutputFormat)
            if baseParams.seed != nil {
                activeSeedMode = .locked
            }
            referenceDraft = ReferenceDraft()
        }
        let image = GeneratedImage(data: data, index: 0, format: format)
        let dims = DataImageView.pixelDimensions(from: data) ?? baseParams.resolution.dimensions
        let completed = GenerationPhase.completed(images: [image], selectedIndex: 0)
        previousCompletedPhase = completed
        previousCompletedDimensions = [dims]
        completedImageDimensions = [dims]
        inpaintMaskState = InpaintMaskState()
        activeFocusedInpaintContext = nil
        phase = completed
        errorState = nil
        if openRefineSheet {
            if supportsImageToolsForActiveServer {
                activeSheet = .refine
            } else {
                activeSheet = nil
                actionAlertMessage = String(localized: "当前服务不支持精修工具")
            }
        }
    }

    var cooccurrencePackStatus: CooccurrenceDataPackStatus {
        settings.catalogPacks.cooccurrencePackStatus
    }

    /// 正向提示词光标所在词节为空、存在其他已完成词条且尚未安装共现预测包时，在键盘栏展示轻量下载入口。
    var showsCooccurrenceDownloadOffer: Bool {
        guard activePromptSegment == .positive else { return false }
        guard !settings.catalogPacks.cooccurrencePackStatus.isInstalled else { return false }
        _ = promptAssistant.isEligibleForCooccurrencePrediction
        let cursorOffset =
            promptEditorMode == .tags
            ? nil
            : promptSelectionTracker.cursorOffset(in: activePromptText)
        let fragment = PromptTagHelper.activeFragment(in: activePromptText, cursorOffset: cursorOffset)
        guard fragment.isEmpty else { return false }
        return !PromptTagHelper.completedContextTokens(in: activePromptText, cursorOffset: cursorOffset).isEmpty
    }

    func handleCooccurrenceOfferTap() {
        promptAssistant.handleCooccurrenceOfferTap()
    }

    func scheduleTagSuggestions(
        for fullPrompt: String,
        cursorOffset: Int? = nil,
        debounceMilliseconds: Int = 60
    ) {
        promptAssistant.scheduleTagSuggestions(
            for: fullPrompt,
            segment: activePromptSegment,
            model: params.model,
            cursorOffset: cursorOffset,
            debounceMilliseconds: debounceMilliseconds
        )
    }

    /// 供多角色面板与配方编辑页复用的本地词库联想与共现预测查询。
    func suggestAuxiliaryTags(for fullPrompt: String, allowPrediction: Bool) async -> [TagSuggestion] {
        await promptAssistant.suggestAuxiliaryTags(for: fullPrompt, allowPrediction: allowPrediction)
    }

    /// 标签视图里联想所依据的完整提示词：已有词条后接草稿。
    var tagDraftContext: String {
        var base = activePromptText
        while let last = base.last, last == "," || last == "，" || last.isWhitespace {
            base.removeLast()
        }
        return base.isEmpty ? tagDraft : "\(base), \(tagDraft)"
    }

    /// 把草稿（或联想词）作为新词条追加到当前分段，随后清空草稿并刷新共现预测。
    func commitTagDraft(_ insertion: String? = nil) {
        let tag = (insertion ?? tagDraft).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tag.isEmpty else { return }
        var base = activePromptText
        while let last = base.last, last == "," || last == "，" || last.isWhitespace {
            base.removeLast()
        }
        activePromptText = (base.isEmpty ? "" : "\(base), ") + tag + ", "
        tagDraft = ""
        scheduleTagSuggestions(for: tagDraftContext, cursorOffset: nil, debounceMilliseconds: 0)
    }

    func applyTagSuggestion(_ suggestion: TagSuggestion) {
        let cursorOffset =
            promptEditorMode == .tags
            ? nil
            : promptSelectionTracker.cursorOffset(in: activePromptText)
        applyTagSuggestion(suggestion, at: cursorOffset)
    }

    func applyTagSuggestion(_ suggestion: TagSuggestion, at cursorOffset: Int?) {
        if promptEditorMode == .tags {
            commitTagDraft(suggestion.insertionTag)
            return
        }
        let replacement = PromptTagHelper.applySuggestion(
            suggestion.insertionTag,
            to: activePromptText,
            cursorOffset: cursorOffset
        )
        let targetSelection = replacement.cursorOffset..<replacement.cursorOffset
        activePromptText = replacement.text
        promptSelectionTracker.setCharacterOffsets(targetSelection, in: replacement.text)
        pendingPromptSelection = targetSelection
        scheduleTagSuggestions(
            for: replacement.text,
            cursorOffset: replacement.cursorOffset,
            debounceMilliseconds: 0
        )
    }

    @discardableResult
    func adjustActivePromptWeight(strengthen: Bool, selection: Range<Int>? = nil) -> Range<Int>? {
        guard
            let result = PromptTagHelper.adjustingTokenWeight(
                in: activePromptText,
                selection: selection,
                strengthen: strengthen,
                style: promptWeightStyle
            )
        else {
            return nil
        }
        activePromptText = result.text
        return result.selection
    }

    /// 当前模型对应的权重写法。
    var promptWeightStyle: PromptWeightStyle {
        PromptWeightStyle(model: selectedModel)
    }

    func replaceActivePromptTagText(at index: Int, with newText: String) {
        guard let updated = PromptTagEditor.replacingText(activePromptText, tokenAt: index, with: newText) else {
            return
        }
        activePromptText = updated
    }

    func adjustActivePromptTag(at index: Int, step: Int) {
        guard
            let updated = PromptTagEditor.adjusting(
                activePromptText,
                tokenAt: index,
                step: step,
                style: promptWeightStyle
            )
        else { return }
        activePromptText = updated
    }

    func resetActivePromptTagWeight(at index: Int) {
        guard let updated = PromptTagEditor.resettingWeight(activePromptText, tokenAt: index) else { return }
        activePromptText = updated
    }

    func removeActivePromptTag(at index: Int) {
        guard let updated = PromptTagEditor.removing(activePromptText, tokenAt: index) else { return }
        activePromptText = updated
    }

    func appendActivePromptToken(_ token: String) {
        if activePromptText.isEmpty {
            activePromptText = token
        } else {
            activePromptText += token
        }
    }

    func clearActivePrompt() {
        promptAssistant.clearSuggestions()
        promptSelectionTracker.clear()
        pendingPromptSelection = nil
        activePromptText = ""
    }

    @discardableResult
    func formatActivePrompt() -> Bool {
        let formatted = PromptTagHelper.formatPrompt(activePromptText)
        let changed = formatted != activePromptText
        if changed {
            activePromptText = formatted
            promptSelectionTracker.clear()
        }
        let suggestionSource = promptEditorMode == .tags ? tagDraftContext : formatted
        scheduleTagSuggestions(for: suggestionSource, cursorOffset: nil, debounceMilliseconds: 0)
        return changed
    }

    var isRunningMagicPrompt: Bool {
        promptAssistant.isRunningMagicPrompt
    }

    var isRunningMagicPromptForActiveSegment: Bool {
        promptAssistant.isRunningMagicPrompt(for: activePromptSegment)
    }

    var canUndoMagicPrompt: Bool {
        promptAssistant.canUndoMagicPrompt(for: activePromptSegment)
    }

    var magicPromptPreviousText: String? {
        promptAssistant.magicPromptState.previousText(for: activePromptSegment)
    }

    func runMagicPrompt(action: LLMPromptAction) {
        runMagicPrompt(.builtIn(action))
    }

    func runMagicPrompt(_ request: AIPromptExecutionRequest) {
        if promptEditorMode == .tags && !tagDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            commitTagDraft()
        }

        let targetSegment = activePromptSegment
        let originalText = activePromptText
        promptAssistant.runMagicPrompt(
            request,
            segment: targetSegment,
            originalText: originalText,
            onApplyResult: { [weak self] transformed, segment in
                self?.applyPromptSilently(transformed, to: segment)
            },
            onError: { [weak self] message in
                self?.actionAlertMessage = message
            }
        )
    }

    func cancelMagicPrompt() {
        promptAssistant.cancelMagicPrompt()
    }

    func undoMagicPrompt() {
        promptAssistant.undoMagicPrompt { backup, segment in
            applyPromptSilently(backup, to: segment)
        }
    }

    func clearMagicPromptUndo() {
        promptAssistant.clearMagicPromptUndo()
    }

    /// 将 AI 看图反推确认后的标签应用到正向提示词（支持去重追加或替换，并记入单步撤销状态）。
    func applyImg2PromptResult(_ prompt: String, replace: Bool) {
        if promptEditorMode == .tags,
            activePromptSegment == .positive,
            !tagDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            commitTagDraft()
        }
        cancelMagicPrompt()

        let previousText = positivePrompt
        let updated = Img2PromptModel.mergedPrompt(
            existing: previousText,
            incoming: prompt,
            replace: replace
        )
        guard updated != previousText else { return }

        promptAssistant.recordExternalUndoableChange(segment: .positive, previousText: previousText)
        applyPromptSilently(updated, to: .positive)
    }

    func openLLMSettingsFromEditor() {
        isMagicPromptUnconfiguredAlertPresented = false
        cancelMagicPrompt()
        clearMagicPromptUndo()
        isPromptEditing = false
        onOpenLLMSettings?()
    }

    func openAIPromptSettingsFromEditor() {
        cancelMagicPrompt()
        clearMagicPromptUndo()
        isPromptEditing = false
        onOpenAIPromptSettings?()
    }

    private func applyPromptSilently(_ text: String, to segment: PromptSegment) {
        isApplyingMagicPromptUpdate = true
        defer { isApplyingMagicPromptUpdate = false }
        switch segment {
        case .positive:
            positivePrompt = text
        case .negative:
            negativePrompt = text
        }
    }

    func saveSelectedImageToPhotos() async {
        guard let selected = phase.selectedImage, !isSavingPhoto else { return }
        isSavingPhoto = true
        defer { isSavingPhoto = false }

        do {
            try await PhotoLibrarySaver.saveImageData(selected.data)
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

    func acceptProducedImages(
        _ images: [GeneratedImage],
        usedParams: ImageGenerationParams,
        stylePresetID: UUID? = nil,
        stylePresetName: String? = nil,
        stylePresetPrompt: String? = nil,
        overrideStylePresetPrompt: Bool = false
    ) {
        guard !images.isEmpty else {
            errorState = .general(message: APIErrorMessage.message(for: .invalidResponse))
            restorePhaseAfterFailure()
            return
        }
        let taggedImages = images.map { image -> GeneratedImage in
            var copy = image
            if copy.galleryRecordID == nil {
                copy.galleryRecordID = UUID()
            }
            return copy
        }
        errorState = nil
        inpaintMaskState = InpaintMaskState()
        activeFocusedInpaintContext = nil
        let fallbackDims = usedParams.resolution.dimensions
        let resolvedDims = taggedImages.map { DataImageView.pixelDimensions(from: $0.data) ?? fallbackDims }
        let completed = GenerationPhase.completed(images: taggedImages, selectedIndex: 0)
        previousCompletedPhase = completed
        previousCompletedDimensions = resolvedDims
        completedImageDimensions = resolvedDims
        liveStream.clearPreviewPayload()
        phase = completed
        completionFeedbackCount += 1
        let resolvedStylePresetID = overrideStylePresetPrompt ? stylePresetID : activeStylePreset?.id
        let resolvedStylePresetName = overrideStylePresetPrompt ? stylePresetName : activeStylePreset?.name
        let resolvedStylePresetPrompt =
            overrideStylePresetPrompt ? stylePresetPrompt : activeStylePreset?.positivePrompt
        let emission = ProducedArtworkEmission(
            images: taggedImages,
            usedParams: usedParams,
            stylePresetID: resolvedStylePresetID,
            stylePresetName: resolvedStylePresetName,
            stylePresetPrompt: resolvedStylePresetPrompt,
            resolvedDimensions: resolvedDims
        )
        onArtworkEmitted?(emission)
        onImagesProduced?(taggedImages, usedParams)
        if settings.supportsSubscriptionForActiveProfile {
            Task {
                await settings.refreshSubscription(silent: true)
            }
        }
    }

    func restorePhaseAfterFailure() {
        liveStream.reset()
        if let previousCompletedPhase {
            completedImageDimensions = previousCompletedDimensions
            phase = previousCompletedPhase
        } else {
            completedImageDimensions = []
            phase = .idle
        }
    }

    func emitProducedImages(
        _ images: [GeneratedImage],
        usedParams: ImageGenerationParams,
        stylePresetID: UUID? = nil,
        stylePresetName: String? = nil,
        stylePresetPrompt: String?,
        resolvedDimensions: [(width: Int, height: Int)]? = nil
    ) {
        let emission = ProducedArtworkEmission(
            images: images,
            usedParams: usedParams,
            stylePresetID: stylePresetID,
            stylePresetName: stylePresetName,
            stylePresetPrompt: stylePresetPrompt,
            resolvedDimensions: resolvedDimensions
        )
        onArtworkEmitted?(emission)
        onImagesProduced?(images, usedParams)
    }

    func enterProcessingPhase() {
        if case .completed = phase {
            previousCompletedPhase = phase
            previousCompletedDimensions = completedImageDimensions
        } else if case .completedComparison = phase {
            previousCompletedPhase = phase
            previousCompletedDimensions = completedImageDimensions
        }
        let previewData = phase.selectedImage?.data
        errorState = nil
        liveStream.beginBatch(initialSlotIndex: 0, initialPreviewData: previewData, completedSteps: nil)
        phase = .generating(
            BatchGenerationState(
                totalCount: 1,
                completedImages: [],
                previewData: nil,
                completedSteps: nil,
                selectedIndex: 0
            )
        )
    }

    func reportAPIError(_ error: APIError) {
        errorState = .from(error)
        restorePhaseAfterFailure()
    }

    func syncCoarsePhaseFlags() {
        let generating = phase.isGenerating || queue.activeJob != nil
        if isGenerating != generating {
            isGenerating = generating
        }
        let completed = phase.selectedImage != nil
        if hasCompletedArtwork != completed {
            hasCompletedArtwork = completed
        }
    }

    func applyReferenceDraft(_ draft: ReferenceDraft) {
        var sanitized = draft
        sanitized.vibeItems = Array(sanitized.vibeItems.prefix(VibeReference.maxCount))
        sanitized.preciseItems = Array(sanitized.preciseItems.prefix(DirectorReference.maxCount))

        // 1. 底图（图生图 / 局部重绘）与精准参考完全解耦，独立同步
        if let source = sanitized.img2imgSourceData {
            let isNewPlainSource =
                sanitized.img2imgSourceData != referenceDraft.img2imgSourceData
                && sanitized.img2imgMaskData == nil
            if isNewPlainSource, let dims = DataImageView.pixelDimensions(from: source) {
                params.resolution = ResolutionPreset.matching(width: dims.width, height: dims.height)
            }
            params.img2img = Img2ImgParameters(
                sourceImageData: source,
                maskData: sanitized.img2imgMaskData,
                strength: sanitized.img2imgStrength,
                noise: sanitized.img2imgNoise,
                colorCorrect: sanitized.img2imgColorCorrect
            )
            if sanitized.img2imgMaskData == nil {
                activeFocusedInpaintContext = nil
            }
        } else {
            params.img2img = nil
            activeFocusedInpaintContext = nil
        }

        // 2. 风格参考（Vibe）与精准参考（Precise Reference）保持官方互斥；
        //    `mode` 仅代表参考图面板当前打开的 Tab，不影响「底图（img2img）与 Vibe 共存」。
        let prefersPrecise =
            !sanitized.preciseItems.isEmpty && (sanitized.mode == .character || sanitized.vibeItems.isEmpty)
        let prefersVibe = !prefersPrecise && !sanitized.vibeItems.isEmpty
        if prefersVibe {
            sanitized.preciseItems = []
            params.directorReferences = []
            params.normalizeVibeStrength = sanitized.vibeItems.count >= 2 && sanitized.normalizeVibeStrength
        } else if prefersPrecise {
            sanitized.vibeItems = []
            params.vibeReferences = []
            params.normalizeVibeStrength = false
            // V5 Full Medium 启用精准参考（非局部重绘）时自动切至 V5 Full 通常高推理模式
            let isInfill = sanitized.img2imgMaskData != nil
            if baseParams.model == .v5FullMedium && !isInfill && sanitized.hasEnabledPreciseReferences {
                baseParams.model = .v5Full
            }
            let targetModel = effectiveModelForPreciseReferences
            params.directorReferences = sanitized.preciseItems.map {
                $0.toDirectorReference(for: targetModel)
            }
        } else {
            params.vibeReferences = []
            params.normalizeVibeStrength = false
            params.directorReferences = []
        }

        referenceDraft = sanitized
    }

    func commitInpaintSession(
        sourceImageData: Data,
        maskState: InpaintMaskState,
        strength: Double,
        preRenderedMaskPNG: Data? = nil,
        preAlignedSourceData: Data? = nil,
        focusedContext: FocusedInpaintContext? = nil
    ) {
        inpaintMaskState = maskState
        // 仅清空与局部重绘互斥的 Vibe；保留精准参考以支持 V4.5 Reference Inpainting
        params.vibeReferences = []
        params.normalizeVibeStrength = false
        referenceDraft.vibeItems = []
        referenceDraft.normalizeVibeStrength = false

        let effectiveSource = preAlignedSourceData ?? sourceImageData
        let targetResolution: ResolutionPreset
        if let focusedContext {
            targetResolution = .custom(
                width: focusedContext.plan.targetWidth,
                height: focusedContext.plan.targetHeight
            )
        } else {
            let rawDims = DataImageView.pixelDimensions(from: sourceImageData) ?? params.resolution.dimensions
            targetResolution = ResolutionPreset.matching(width: rawDims.width, height: rawDims.height)
        }
        let alignedDims = targetResolution.dimensions
        let resolvedMaskPNG: Data? =
            if let preRenderedMaskPNG, !preRenderedMaskPNG.isEmpty {
                preRenderedMaskPNG
            } else if maskState.hasPaintedRegion {
                maskState.renderMaskPNG(width: alignedDims.width, height: alignedDims.height)
            } else {
                nil
            }
        if let maskPNG = resolvedMaskPNG {
            activeFocusedInpaintContext = focusedContext
            params.resolution = targetResolution
            params.img2img = Img2ImgParameters(
                sourceImageData: effectiveSource,
                maskData: maskPNG,
                strength: strength,
                colorCorrect: referenceDraft.img2imgColorCorrect
            )
            referenceDraft.mode = .img2img
            referenceDraft.img2imgSourceData = effectiveSource
            referenceDraft.img2imgMaskData = maskPNG
            referenceDraft.img2imgStrength = strength
        } else {
            activeFocusedInpaintContext = nil
            params.img2img = nil
            referenceDraft.img2imgSourceData = nil
            referenceDraft.img2imgMaskData = nil
        }
    }

    /// 对当前画布选中成图执行 Enhance / V5 Max✨ Enhance 二次增强细化。
    func runEnhanceForSelectedImage(
        promptOverride: String? = nil,
        strength: Double,
        noise: Double,
        colorCorrect: Bool = true,
        scaleOption: EnhanceScaleOption,
        declaredBlurSigma: Double? = nil
    ) {
        guard !isGenerating else {
            actionAlertMessage = String(localized: "请等待当前队列完成后再执行增强")
            return
        }
        guard let selected = phase.selectedImage else { return }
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

        guard service.supportsImg2Img else {
            actionAlertMessage = String(localized: "当前服务不支持增强细化")
            return
        }

        // 基于含激活画风配方的参数快照发起 Enhance，同时清空未规整的脏参考图，避免多扣参考费或触发 400
        var snapshotParams = resolvedParamsForGeneration()
        if let promptOverride {
            let trimmed = promptOverride.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                if let preset = activeStylePreset {
                    snapshotParams.prompt = PromptTagHelper.mergePrompts(trimmed, with: preset.positivePrompt)
                } else {
                    snapshotParams.prompt = trimmed
                }
            }
        }
        snapshotParams.directorReferences = []
        snapshotParams.vibeReferences = []
        snapshotParams.normalizeVibeStrength = false
        snapshotParams.sampleCount = 1
        snapshotParams.seed = nil

        let sourceDims = DataImageView.pixelDimensions(from: selected.data) ?? snapshotParams.resolution.dimensions
        let targetResolution: ResolutionPreset
        if scaleOption == .scale15x {
            let scaled = MaxEnhanceGeometry.scaled15xResolution(
                inputWidth: sourceDims.width,
                inputHeight: sourceDims.height
            )
            targetResolution = .custom(width: scaled.width, height: scaled.height)
        } else {
            targetResolution = ResolutionPreset.matching(width: sourceDims.width, height: sourceDims.height)
        }
        let targetDims = targetResolution.dimensions
        let canUseMax =
            scaleOption == .v5MaxEnhance
            && MaxEnhanceGeometry.canApplyMaxEnhance(
                model: snapshotParams.model,
                inputWidth: targetDims.width,
                inputHeight: targetDims.height,
                isInfill: false
            )
        snapshotParams.resolution = targetResolution

        let stylePresetID = activeStylePreset?.id
        let stylePresetName = activeStylePreset?.name
        let stylePresetPrompt = activeStylePreset?.positivePrompt
        enterProcessingPhase()
        generationTask?.cancel()
        let runToken = UUID()
        activeGenerationToken = runToken
        backgroundGuard.begin(name: "NovelNative.EnhanceImage")
        generationTask = Task { [weak self] in
            guard let self else { return }
            let preparedSource: Data =
                if sourceDims.width != targetDims.width || sourceDims.height != targetDims.height,
                    let resized = await ReferenceImageNormalizer.resizeImageToExactDimensions(
                        selected.data,
                        width: targetDims.width,
                        height: targetDims.height
                    )
                {
                    resized
                } else {
                    selected.data
                }
            guard !Task.isCancelled else { return }

            var enhanceParams = snapshotParams
            enhanceParams.img2img = Img2ImgParameters(
                sourceImageData: preparedSource,
                maskData: nil,
                strength: strength,
                noise: noise,
                colorCorrect: colorCorrect,
                upscaledEnhance: canUseMax,
                upscaleBlurSigma: canUseMax ? declaredBlurSigma : nil
            )

            let recoveryTaskID = self.beginRecoveryTracking(
                params: enhanceParams,
                stylePresetID: stylePresetID,
                stylePresetName: stylePresetName,
                stylePresetPrompt: stylePresetPrompt,
                isStreaming: false
            )
            defer {
                self.clearActiveRecoveryMetadata(matching: recoveryTaskID)
                if self.activeGenerationToken == runToken {
                    self.backgroundGuard.end()
                    self.activeGenerationToken = nil
                    self.drainPendingQueueAfterProcessingToolIfNeeded()
                }
            }
            do throws(APIError) {
                let output = try await PendingGenerationRecoveryStore.withTaskID(recoveryTaskID) {
                    () async throws(APIError) in
                    try await service.generateImages(enhanceParams)
                }
                guard !Task.isCancelled else { return }
                self.acceptProducedImages(
                    output,
                    usedParams: enhanceParams,
                    stylePresetID: stylePresetID,
                    stylePresetName: stylePresetName,
                    stylePresetPrompt: stylePresetPrompt,
                    overrideStylePresetPrompt: true
                )
            } catch {
                guard !Task.isCancelled else { return }
                self.reportProcessingError(error)
            }
        }
    }

    /// 对当前选中成图一键生成相似构图变体（Generate Varieties：保持提示词，以轻度 img2img + 随机种子衍生）。
    func generateVariationsForSelectedImage() {
        runEnhanceForSelectedImage(
            promptOverride: nil,
            strength: 0.70,
            noise: 0.0,
            colorCorrect: true,
            scaleOption: .original,
            declaredBlurSigma: nil
        )
    }

    /// 接收本地 Core ML 放大产出的高清图像，作为新成图展示至画布并自动写入图库（不消耗 Anlas）。
    func acceptLocalUpscaledImage(_ output: LocalUpscaleOutput) {
        let produced = GeneratedImage(
            data: output.imageData,
            seed: currentStageImageSeed.map(Int.init),
            format: output.format
        )
        acceptProducedImages([produced], usedParams: params)
    }

    func upscaleSelectedImage(declaredBlurSigma: Double? = nil) {
        guard !isGenerating else {
            actionAlertMessage = String(localized: "请等待当前队列完成后再执行放大")
            return
        }
        guard let selected = phase.selectedImage else { return }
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

        guard service.supportsImageTools else {
            actionAlertMessage = String(localized: "当前服务不支持精修工具")
            return
        }

        let snapshotParams = params
        let stylePresetID = activeStylePreset?.id
        let stylePresetName = activeStylePreset?.name
        let stylePresetPrompt = activeStylePreset?.positivePrompt
        enterProcessingPhase()
        generationTask?.cancel()
        let runToken = UUID()
        activeGenerationToken = runToken
        backgroundGuard.begin(name: "NovelNative.UpscaleImage")
        generationTask = Task { [weak self] in
            guard let self else { return }
            let recoveryTaskID = self.beginRecoveryTracking(
                params: snapshotParams,
                stylePresetID: stylePresetID,
                stylePresetName: stylePresetName,
                stylePresetPrompt: stylePresetPrompt,
                isStreaming: false
            )
            defer {
                self.clearActiveRecoveryMetadata(matching: recoveryTaskID)
                if self.activeGenerationToken == runToken {
                    self.backgroundGuard.end()
                    self.activeGenerationToken = nil
                    self.drainPendingQueueAfterProcessingToolIfNeeded()
                }
            }
            do throws(APIError) {
                let request = UpscaleRequest(
                    imageData: selected.data,
                    model: snapshotParams.model.upscaleVariant,
                    declaredBlurSigma: declaredBlurSigma
                )
                let output = try await PendingGenerationRecoveryStore.withTaskID(recoveryTaskID) {
                    () async throws(APIError) in
                    try await service.upscaleImage(request)
                }
                guard !Task.isCancelled else { return }
                self.acceptProducedImages(
                    output,
                    usedParams: snapshotParams,
                    stylePresetID: stylePresetID,
                    stylePresetName: stylePresetName,
                    stylePresetPrompt: stylePresetPrompt,
                    overrideStylePresetPrompt: true
                )
            } catch {
                guard !Task.isCancelled else { return }
                self.reportProcessingError(error)
            }
        }
    }

    func runDirectorTool(
        kind: DirectorToolKind,
        emotion: DirectorEmotion,
        emotionPrompt: String = "",
        colorizePrompt: String,
        defry: Int,
        keepBubbles: Bool = false
    ) {
        guard !isGenerating else {
            actionAlertMessage = String(localized: "请等待当前队列完成后再执行精修工具")
            return
        }
        guard let selected = phase.selectedImage else { return }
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

        guard service.supportsImageTools else {
            actionAlertMessage = String(localized: "当前服务不支持精修工具")
            return
        }

        let dims = DataImageView.pixelDimensions(from: selected.data) ?? params.resolution.dimensions
        let snapshotParams = params
        let stylePresetID = activeStylePreset?.id
        let stylePresetName = activeStylePreset?.name
        let stylePresetPrompt = activeStylePreset?.positivePrompt
        let effectiveKind: DirectorToolKind = (kind == .declutter && keepBubbles) ? .declutterKeepBubbles : kind
        let request: AugmentImageRequest
        switch effectiveKind {
        case .emotion:
            request = .emotion(
                emotion,
                prompt: emotionPrompt,
                intensityReduction: defry,
                width: dims.width,
                height: dims.height,
                imageData: selected.data
            )
        case .colorize:
            request = .colorize(
                prompt: colorizePrompt,
                defry: defry,
                width: dims.width,
                height: dims.height,
                imageData: selected.data
            )
        default:
            request = AugmentImageRequest(
                reqType: effectiveKind,
                width: dims.width,
                height: dims.height,
                imageData: selected.data
            )
        }

        enterProcessingPhase()
        generationTask?.cancel()
        let runToken = UUID()
        activeGenerationToken = runToken
        backgroundGuard.begin(name: "NovelNative.DirectorTool")
        generationTask = Task { [weak self] in
            guard let self else { return }
            let recoveryTaskID = self.beginRecoveryTracking(
                params: snapshotParams,
                stylePresetID: stylePresetID,
                stylePresetName: stylePresetName,
                stylePresetPrompt: stylePresetPrompt,
                isStreaming: false
            )
            defer {
                self.clearActiveRecoveryMetadata(matching: recoveryTaskID)
                if self.activeGenerationToken == runToken {
                    self.backgroundGuard.end()
                    self.activeGenerationToken = nil
                    self.drainPendingQueueAfterProcessingToolIfNeeded()
                }
            }
            do throws(APIError) {
                let output = try await PendingGenerationRecoveryStore.withTaskID(recoveryTaskID) {
                    () async throws(APIError) in
                    try await service.augmentImage(request)
                }
                guard !Task.isCancelled else { return }
                self.acceptProducedImages(
                    output,
                    usedParams: snapshotParams,
                    stylePresetID: stylePresetID,
                    stylePresetName: stylePresetName,
                    stylePresetPrompt: stylePresetPrompt,
                    overrideStylePresetPrompt: true
                )
            } catch {
                guard !Task.isCancelled else { return }
                self.reportProcessingError(error)
            }
        }
    }

    /// 解析本次生图实际生效的 Vibe 源图：
    /// 手动在参考图面板配置了 Vibe 时优先使用手动图；若未启用互斥的图生图或角色参考，则读取当前激活配方的 Vibe 参考图。
    func effectiveVibeSourceItems(
        for baseParams: ImageGenerationParams,
        recipeAttachments: [StylePresetVibeAttachment]? = nil
    ) -> [VibeSourceItem] {
        referenceCanvas.effectiveVibeSourceItems(
            for: baseParams,
            recipeAttachments: recipeAttachments ?? activeStylePreset?.vibeAttachments ?? []
        )
    }

    func resolveVibeReferencesIfNeeded(
        service: any ImageService,
        baseParams: ImageGenerationParams,
        recipeAttachments: [StylePresetVibeAttachment]? = nil,
        manualVibeItemsOverride: [VibeSourceItem]? = nil,
        hasEnabledPreciseReferencesOverride: Bool? = nil
    ) async throws(APIError) -> [VibeReference] {
        try await referenceCanvas.resolveVibeReferencesIfNeeded(
            service: service,
            baseParams: baseParams,
            recipeAttachments: recipeAttachments ?? activeStylePreset?.vibeAttachments ?? [],
            manualVibeItemsOverride: manualVibeItemsOverride,
            hasEnabledPreciseReferencesOverride: hasEnabledPreciseReferencesOverride
        ) { [weak self] attachmentID, fileName, modelKeys, signatures in
            self?.recordPersistedRecipeVibePreencoding(
                attachmentID: attachmentID,
                fileName: fileName,
                modelKeys: modelKeys,
                signatures: signatures
            )
        }
    }

    private func recordPersistedRecipeVibePreencoding(
        attachmentID: UUID,
        fileName: String,
        modelKeys: [String],
        signatures: [String]
    ) {
        recipes.recordPersistedRecipeVibePreencoding(
            attachmentID: attachmentID,
            fileName: fileName,
            modelKeys: modelKeys,
            signatures: signatures
        )
    }

    private func reportProcessingError(_ error: APIError) {
        if previousCompletedPhase != nil {
            restorePhaseAfterFailure()
            actionAlertMessage = APIErrorMessage.message(for: error)
        } else {
            reportAPIError(error)
        }
    }

    private static func lightweightRecoveryParams(from params: ImageGenerationParams) -> ImageGenerationParams {
        var copy = params
        copy.img2img = nil
        copy.vibeReferences = []
        copy.directorReferences = []
        return copy
    }

    /// 注册单条后台恢复元数据；`replaceExisting` 为 `true` 时会先清理旧的活跃追踪 ID，并发对比场景传 `false` 以保留多条独立追踪。
    func beginRecoveryTracking(
        params: ImageGenerationParams,
        stylePresetID: UUID? = nil,
        stylePresetName: String? = nil,
        stylePresetPrompt: String?,
        isStreaming: Bool,
        replaceExisting: Bool = true
    ) -> String {
        if replaceExisting {
            clearActiveRecoveryMetadata()
        }
        let taskID = UUID().uuidString
        let metadata = PendingGenerationMetadata(
            taskID: taskID,
            params: Self.lightweightRecoveryParams(from: params),
            stylePresetID: stylePresetID,
            stylePresetName: stylePresetName,
            stylePresetPrompt: stylePresetPrompt,
            isStreaming: isStreaming,
            serverID: settings.activeProfile.id
        )
        do {
            try recoveryStore.save(metadata)
            activeRecoveryTaskIDs.insert(taskID)
        } catch {
            Log.storage.error("写入后台恢复元数据失败: \(String(describing: error))")
        }
        return taskID
    }

    func clearActiveRecoveryMetadata(matching expectedTaskID: String? = nil) {
        if let expectedTaskID {
            recoveryStore.remove(taskID: expectedTaskID)
            activeRecoveryTaskIDs.remove(expectedTaskID)
            return
        }
        let pendingIDs = activeRecoveryTaskIDs
        activeRecoveryTaskIDs.removeAll()
        for taskID in pendingIDs {
            recoveryStore.remove(taskID: taskID)
        }
    }

    func finalizeBatchGeneration(
        _ images: [GeneratedImage],
        dimensions: [(width: Int, height: Int)]? = nil,
        updateStage: Bool = true,
        clearInpaintState: Bool = true,
        consumedFocusedContext: FocusedInpaintContext? = nil
    ) {
        guard !images.isEmpty else {
            if updateStage {
                errorState = .general(message: APIErrorMessage.message(for: .invalidResponse))
                restorePhaseAfterFailure()
            }
            return
        }
        errorState = nil
        if clearInpaintState {
            inpaintMaskState = InpaintMaskState()
            if consumedFocusedContext == nil || activeFocusedInpaintContext == consumedFocusedContext {
                activeFocusedInpaintContext = nil
            }
        }
        if updateStage {
            if let dimensions {
                completedImageDimensions = dimensions
            }
            liveStream.clearPreviewPayload()
            let safeIndex = min(max(phase.selectedPageIndex, 0), images.count - 1)
            let completed = GenerationPhase.completed(images: images, selectedIndex: safeIndex)
            previousCompletedPhase = completed
            previousCompletedDimensions = completedImageDimensions
            phase = completed
        }
        completionFeedbackCount += 1
        if settings.supportsSubscriptionForActiveProfile {
            Task {
                await settings.refreshSubscription(silent: true)
            }
        }
    }

    func executeGeneration(
        service: any ImageService,
        initialParams: ImageGenerationParams,
        seedMode: SeedMode,
        startAtBaseSeed: Bool,
        stylePresetID: UUID? = nil,
        stylePresetName: String? = nil,
        stylePresetPrompt: String?,
        recipeVibeAttachments: [StylePresetVibeAttachment],
        referenceSnapshot: QueueReferenceSnapshot,
        focusedInpaintContext: FocusedInpaintContext?,
        useStreaming: Bool,
        updatesStageDuringExecution: Bool
    ) async -> Bool {
        let totalCount = max(1, initialParams.sampleCount)
        let usedInpaintMask = initialParams.img2img?.maskData != nil
        let focusedContext: FocusedInpaintContext? = usedInpaintMask ? focusedInpaintContext : nil

        do throws(APIError) {
            var resolvedParams = initialParams
            let hasEnabledDirectorRefs =
                resolvedParams.directorReferences.contains(where: \.isEnabled)
                || referenceSnapshot.hasEnabledPreciseReferences
            let hasManualVibe =
                !referenceSnapshot.manualVibeItems.isEmpty
                && !hasEnabledDirectorRefs
            let hasRecipeVibe =
                !hasManualVibe
                && resolvedParams.img2img == nil
                && !hasEnabledDirectorRefs
                && !recipeVibeAttachments.isEmpty

            if service.supportsVibeTransfer, hasManualVibe || hasRecipeVibe {
                let encodedVibes = try await resolveVibeReferencesIfNeeded(
                    service: service,
                    baseParams: resolvedParams,
                    recipeAttachments: recipeVibeAttachments,
                    manualVibeItemsOverride: referenceSnapshot.manualVibeItems,
                    hasEnabledPreciseReferencesOverride: referenceSnapshot.hasEnabledPreciseReferences
                )
                guard !Task.isCancelled else { return false }
                resolvedParams.vibeReferences = encodedVibes
                if hasManualVibe {
                    resolvedParams.normalizeVibeStrength =
                        referenceSnapshot.manualVibeItems.count >= 2 && referenceSnapshot.normalizeVibeStrength
                }
            }

            // 按模型规整启用的精准参考图：V5 走 97 档比例桶 cover+crop 保留透明通道；V4.5 走黑边居中三画布
            let isInfillAction = resolvedParams.img2img?.maskData != nil
            let allowsPreciseRefs = !isInfillAction || !resolvedParams.model.isV5Family
            if allowsPreciseRefs && hasEnabledDirectorRefs {
                let isV5Target = resolvedParams.model.isV5Family
                var normalizedRefs = resolvedParams.directorReferences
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
                resolvedParams.directorReferences = normalizedRefs
            }

            var canUseStreaming = useStreaming && service.supportsLivePreviewStream
            let originalOriginSeed = resolvedParams.seed
            let batchBaseSeed: UInt32
            let effectiveStartAtBaseSeed: Bool
            var lastCommittedSeed: UInt32?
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
                batchBaseSeed = resolvedParams.seed ?? ImageGenerationParams.randomSeed()
                effectiveStartAtBaseSeed = startAtBaseSeed
                lastCommittedSeed = resolvedParams.seed
            }

            var jobProducedImages: [GeneratedImage] = []
            var jobProducedDimensions: [(width: Int, height: Int)] = []

            for sampleOffset in 0..<totalCount {
                guard !Task.isCancelled else { return false }

                var singleParams = resolvedParams
                singleParams.sampleCount = 1
                let concreteSeed: UInt32
                switch seedMode {
                case .random:
                    concreteSeed = ImageGenerationParams.randomSeed()
                case .locked:
                    concreteSeed = ImageGenerationParams.stepSeed(batchBaseSeed, by: sampleOffset)
                case .increment:
                    let delta = effectiveStartAtBaseSeed ? sampleOffset : (sampleOffset + 1)
                    concreteSeed = ImageGenerationParams.stepSeed(batchBaseSeed, by: delta)
                case .decrement:
                    let delta = effectiveStartAtBaseSeed ? -sampleOffset : -(sampleOffset + 1)
                    concreteSeed = ImageGenerationParams.stepSeed(batchBaseSeed, by: delta)
                }
                singleParams.seed = concreteSeed

                queue.updateActiveStepProgress(nil)
                if updatesStageDuringExecution {
                    liveStream.beginSlot(index: sampleOffset, completedSteps: 0)
                }

                let outcome = try await generateSingleSample(
                    service: service,
                    singleParams: singleParams,
                    stylePresetID: stylePresetID,
                    stylePresetName: stylePresetName,
                    stylePresetPrompt: stylePresetPrompt,
                    sampleOffset: sampleOffset,
                    concreteSeed: concreteSeed,
                    allowStreaming: canUseStreaming,
                    updatesStagePreview: updatesStageDuringExecution
                )
                canUseStreaming = outcome.canContinueStreaming

                guard !Task.isCancelled else { return false }
                guard var sampleImage = outcome.image else {
                    throw .invalidResponse
                }

                // Focused Inpainting：将服务端返回的高清局部结果羽化无缝合成回完整原图并还原原始尺寸
                var persistedParams = singleParams
                if let focusedContext,
                    let composited = await FocusedInpaintProcessor.compositeResult(
                        inpaintedCropData: sampleImage.data,
                        ontoOriginal: focusedContext.originalSourceData,
                        plan: focusedContext.plan,
                        maskPNGData: focusedContext.maskPNGData
                    )
                {
                    guard !Task.isCancelled else { return false }
                    sampleImage.data = composited
                    sampleImage.format = .png
                    persistedParams.resolution = ResolutionPreset.matching(
                        width: focusedContext.plan.sourceWidth,
                        height: focusedContext.plan.sourceHeight
                    )
                }

                // 仅在真正产出成图后消费首轮手动种子并推进 +1/-1 种子与队列游标，避免失败重试跳号
                if sampleOffset == 0 && effectiveStartAtBaseSeed && baseParams.seed == lastCommittedSeed {
                    pendingFreshManualSeed = false
                }
                switch seedMode {
                case .increment, .decrement:
                    if let originSeed = originalOriginSeed {
                        queue.seedCursor = QueueSeedCursor(
                            originSeed: originSeed,
                            mode: seedMode,
                            lastCommittedSeed: concreteSeed
                        )
                    }
                    if activeSeedMode == seedMode && baseParams.seed == lastCommittedSeed {
                        baseParams.seed = concreteSeed
                        lastCommittedSeed = concreteSeed
                    }
                default:
                    break
                }

                if sampleImage.galleryRecordID == nil {
                    sampleImage.galleryRecordID = UUID()
                }

                let dims =
                    DataImageView.pixelDimensions(from: sampleImage.data) ?? persistedParams.resolution.dimensions
                jobProducedImages.append(sampleImage)
                jobProducedDimensions.append(dims)
                if updatesStageDuringExecution {
                    completedImageDimensions.append(dims)
                }

                persistedParams.outputFormat = sampleImage.format ?? singleParams.outputFormat
                emitProducedImages(
                    [sampleImage],
                    usedParams: persistedParams,
                    stylePresetID: stylePresetID,
                    stylePresetName: stylePresetName,
                    stylePresetPrompt: stylePresetPrompt,
                    resolvedDimensions: [dims]
                )
                queue.recordActiveSampleCompleted()

                var updatedImages: [GeneratedImage]
                if updatesStageDuringExecution, case .generating(var current) = phase {
                    current.completedImages.append(sampleImage)
                    current.previewData = nil
                    current.completedSteps = 0
                    updatedImages = current.completedImages
                    if sampleOffset + 1 < totalCount {
                        phase = .generating(current)
                    }
                } else {
                    updatedImages = jobProducedImages
                }

                if sampleOffset + 1 == totalCount {
                    guard !Task.isCancelled else { return false }
                    let shouldPresentOnStage = updatesStageDuringExecution || canPresentCompletedQueueResultOnStage
                    finalizeBatchGeneration(
                        updatedImages,
                        dimensions: shouldPresentOnStage ? jobProducedDimensions : nil,
                        updateStage: shouldPresentOnStage,
                        clearInpaintState: usedInpaintMask,
                        consumedFocusedContext: focusedContext
                    )
                }
            }
            return true
        } catch {
            guard !Task.isCancelled else { return false }
            let producedImages = updatesStageDuringExecution ? phase.availableImages : []
            if !producedImages.isEmpty {
                finalizeBatchGeneration(producedImages, updateStage: true)
                actionAlertMessage = APIErrorMessage.message(for: error)
            } else if !queue.queuedJobs.isEmpty {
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

    func generateSingleSample(
        service: any ImageService,
        singleParams: ImageGenerationParams,
        stylePresetID: UUID? = nil,
        stylePresetName: String? = nil,
        stylePresetPrompt: String?,
        sampleOffset: Int,
        concreteSeed: UInt32,
        allowStreaming: Bool,
        updatesStagePreview: Bool = true
    ) async throws(APIError) -> (image: GeneratedImage?, canContinueStreaming: Bool) {
        var canContinueStreaming = allowStreaming

        if canContinueStreaming {
            let streamTaskID = beginRecoveryTracking(
                params: singleParams,
                stylePresetID: stylePresetID,
                stylePresetName: stylePresetName,
                stylePresetPrompt: stylePresetPrompt,
                isStreaming: true
            )
            do {
                let streamed = try await PendingGenerationRecoveryStore.withTaskID(streamTaskID) {
                    () async throws(APIError) in
                    try await consumeSingleSampleStream(
                        service: service,
                        params: singleParams,
                        sampleOffset: sampleOffset,
                        seed: concreteSeed,
                        updatesStagePreview: updatesStagePreview
                    )
                }
                clearActiveRecoveryMetadata(matching: streamTaskID)
                if let streamed {
                    return (streamed, true)
                }
                if Task.isCancelled {
                    return (nil, true)
                }
            } catch .http(let status, _) where status == 404 || status == 405 || status == 501 {
                clearActiveRecoveryMetadata(matching: streamTaskID)
                canContinueStreaming = false
            } catch .server(status: 501, _) {
                clearActiveRecoveryMetadata(matching: streamTaskID)
                canContinueStreaming = false
            }

            if canContinueStreaming {
                // 200 OK 流式建连后 EOF 未收到终帧：远端大概率已完成推理并扣费，严禁自动回退同步接口触发二次扣费
                throw .invalidResponse
            }
        }

        if Task.isCancelled {
            return (nil, canContinueStreaming)
        }

        let syncTaskID = beginRecoveryTracking(
            params: singleParams,
            stylePresetID: stylePresetID,
            stylePresetName: stylePresetName,
            stylePresetPrompt: stylePresetPrompt,
            isStreaming: false
        )
        let images = try await PendingGenerationRecoveryStore.withTaskID(syncTaskID) {
            () async throws(APIError) in
            try await service.generateImages(singleParams)
        }
        clearActiveRecoveryMetadata(matching: syncTaskID)

        if var first = images.first {
            first.index = sampleOffset
            first.seed = first.seed ?? Int(concreteSeed)
            return (first, canContinueStreaming)
        }
        return (nil, canContinueStreaming)
    }

    private func consumeSingleSampleStream(
        service: any ImageService,
        params: ImageGenerationParams,
        sampleOffset: Int,
        seed: UInt32,
        updatesStagePreview: Bool
    ) async throws(APIError) -> GeneratedImage? {
        let stream = try await service.generateImageStream(params)
        let expectedSteps = Double(max(1, params.model.isV5Medium ? 14 : params.steps))

        do {
            for try await event in stream {
                if Task.isCancelled {
                    return nil
                }
                switch event.kind {
                case .intermediate:
                    let completedStep = event.stepIndex.map { $0 + 1 }
                    if let completedStep {
                        queue.updateActiveStepProgress(min(0.95, Double(completedStep) / expectedSteps))
                    }
                    if updatesStagePreview {
                        liveStream.updateIntermediate(
                            sampleIndex: sampleOffset,
                            imageData: event.imageData,
                            completedSteps: completedStep
                        )
                    }
                case .final:
                    queue.updateActiveStepProgress(1.0)
                    if updatesStagePreview {
                        liveStream.markFinal(
                            sampleIndex: sampleOffset,
                            imageData: event.imageData,
                            completedSteps: params.steps
                        )
                    }
                    return GeneratedImage(
                        data: event.imageData,
                        index: sampleOffset,
                        seed: Int(seed),
                        format: event.format
                    )
                }
            }
        } catch let error as APIError {
            throw error
        } catch {
            if Task.isCancelled {
                return nil
            }
            throw .invalidResponse
        }

        return nil
    }
}

#if DEBUG
    extension GenerateModel {
        static func preview(
            dependencies: AppDependencies = .preview(),
            settings: SettingsModel? = nil,
            stylePresetStore: StylePresetStore = .inMemory(),
            parameterStore: GenerationParameterStore = .inMemory()
        ) -> GenerateModel {
            let resolvedSettings = settings ?? SettingsModel.preview(dependencies: dependencies)
            let previewPendingDir = FileManager.default.temporaryDirectory.appending(
                path: "NovelNativePreviewPending-\(UUID().uuidString)",
                directoryHint: .isDirectory
            )
            return GenerateModel(
                settings: resolvedSettings,
                imageFiles: dependencies.imageFiles,
                recipeImageFiles: dependencies.recipeImageFiles,
                stylePresetStore: stylePresetStore,
                parameterStore: parameterStore,
                tagCatalog: dependencies.tagCatalog,
                cooccurrencePack: dependencies.cooccurrencePack,
                danbooruOnline: dependencies.danbooruOnline,
                translationCoordinator: dependencies.translationCoordinator,
                backgroundGuard: .noop(),
                recoveryStore: PendingGenerationRecoveryStore(directoryURL: previewPendingDir)
            )
        }
    }
#endif
