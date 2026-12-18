import Foundation
import NovelCore
import Observation
import SwiftData

/// 图库作品送往生成页执行二创的动作类型。
enum GalleryArtworkCreationAction: Equatable, Sendable {
    case enhance
    case inpaint
    case sketch
    case variations
    case refine
    case replicateStyle(includeArtistTags: Bool)
}

/// 组合根：持有各功能的 Model，并把依赖分发下去。整个 App 只创建一次。
@MainActor
@Observable
final class AppModel {
    struct PendingOpenedVibeDocument: Equatable, Sendable {
        let document: VibeTransferDocument
        let suggestedName: String?
    }

    enum LocalUpscaleOrigin {
        case generateStage
        case galleryRecord(GalleryRecord)
    }

    enum RootModal: Identifiable {
        case stylePreset(StylePresetDraft)
        case img2Prompt(Img2PromptRequestContext)
        case localUpscale(LocalUpscaleSessionModel, LocalUpscaleOrigin)

        var id: String {
            switch self {
            case .stylePreset(let draft):
                return "stylePreset-\(draft.id.uuidString)"
            case .img2Prompt(let context):
                return "img2Prompt-\(context.id.uuidString)"
            case .localUpscale(let session, _):
                return "localUpscale-\(session.target.id.uuidString)"
            }
        }
    }

    var selectedTab: AppTab = .generate
    var isRecipeSelecting = false
    var isOnboardingPresented = false
    var activeRootModal: RootModal?
    var pendingOpenedVibeDocument: PendingOpenedVibeDocument?
    var incomingURLAlertMessage: String?

    var stylePresetEditorDraft: StylePresetDraft? {
        get {
            if case .stylePreset(let draft) = activeRootModal {
                return draft
            }
            return nil
        }
        set {
            if let newValue {
                cancelPendingGalleryImageLoads()
                activeRootModal = .stylePreset(newValue)
            } else if case .stylePreset = activeRootModal {
                activeRootModal = nil
            }
        }
    }

    var activeImg2PromptContext: Img2PromptRequestContext? {
        get {
            if case .img2Prompt(let context) = activeRootModal {
                return context
            }
            return nil
        }
        set {
            if let newValue {
                activeRootModal = .img2Prompt(newValue)
            } else if case .img2Prompt = activeRootModal {
                activeRootModal = nil
            }
        }
    }

    /// 程序化切换根级 Tab 前触发，供 `RootView` 的过渡协调器在旧页离场前捕获快照。
    @ObservationIgnored var onWillChangeTab: ((AppTab, AppTab) -> Void)?
    /// 本地放大完成后递增，供常驻 `RootView` 播放 `.success` 触觉（避免弹窗同帧销毁吞震动）。
    private(set) var localUpscaleCompletionFeedbackCount = 0

    let modelContainer: ModelContainer
    let settings: SettingsModel
    let generate: GenerateModel
    let gallery: GalleryModel

    private let recoveryStore: PendingGenerationRecoveryStore
    private let localUpscalerModels: any LocalUpscalerModelManaging
    private let localUpscalerEngine: any LocalUpscalerExecuting
    private let appUserDefaults: UserDefaults
    private let usesLiveBackgroundGuard: Bool
    private var incomingURLTask: Task<Void, Never>?
    private var deferredSheetTask: Task<Void, Never>?
    private var openRefineTask: Task<Void, Never>?
    private var openRefineGeneration: UInt64 = 0
    private var img2PromptLoadTask: Task<Void, Never>?
    private var img2PromptLoadGeneration: UInt64 = 0
    private var localUpscaleLoadTask: Task<Void, Never>?
    private var localUpscaleLoadGeneration: UInt64 = 0

    init(
        dependencies: AppDependencies,
        userDefaults: UserDefaults? = nil,
        recoveryStore: PendingGenerationRecoveryStore? = nil
    ) {
        let modelContainer = dependencies.modelContainer
        let resolvedUserDefaults =
            userDefaults
            ?? (dependencies.isLive ? .standard : Self.makeIsolatedUserDefaults())
        let resolvedRecoveryStore =
            recoveryStore
            ?? (dependencies.isLive
                ? .shared
                : PendingGenerationRecoveryStore(
                    directoryURL: FileManager.default.temporaryDirectory.appending(
                        path: "NovelNativePreviewPending-\(UUID().uuidString)",
                        directoryHint: .isDirectory
                    )
                ))
        let resolvedBackgroundGuard: BackgroundExecutionGuard = dependencies.isLive ? .live() : .noop()

        let catalogPacks = CatalogPacksSettingsModel(
            fullCatalogPack: dependencies.fullCatalogPack,
            zhDictionaryPack: dependencies.zhDictionaryPack,
            cooccurrencePack: dependencies.cooccurrencePack,
            userDefaults: resolvedUserDefaults
        )
        let llmSettings = LLMSettingsModel(
            credentials: dependencies.credentials,
            profileStore: dependencies.llmProfiles,
            promptStore: dependencies.aiPromptStore,
            service: dependencies.llmService,
            userDefaults: resolvedUserDefaults
        )
        let translationSettings = TranslationSettingsModel(
            credentials: dependencies.credentials,
            settingsStore: dependencies.translationSettings,
            coordinator: dependencies.translationCoordinator
        )
        let localUpscaleModelsSettings = LocalUpscaleModelsSettingsModel(
            modelStore: dependencies.localUpscalerModels
        )
        let settingsModel = SettingsModel(
            credentials: dependencies.credentials,
            servers: dependencies.servers,
            http: dependencies.http,
            imageFiles: dependencies.imageFiles,
            catalogPacks: catalogPacks,
            llm: llmSettings,
            translation: translationSettings,
            localUpscaleModels: localUpscaleModelsSettings,
            userDefaults: resolvedUserDefaults
        )
        settingsModel.load()

        let persistedStoreUserDefaults: UserDefaults? =
            (dependencies.isLive || userDefaults != nil) ? resolvedUserDefaults : nil
        let presetStore = StylePresetStore(userDefaults: dependencies.isLive ? resolvedUserDefaults : nil)
        let parameterStore = GenerationParameterStore(userDefaults: persistedStoreUserDefaults)
        let generateModel = GenerateModel(
            settings: settingsModel,
            imageFiles: dependencies.imageFiles,
            recipeImageFiles: dependencies.recipeImageFiles,
            stylePresetStore: presetStore,
            parameterStore: parameterStore,
            tagCatalog: dependencies.tagCatalog,
            cooccurrencePack: dependencies.cooccurrencePack,
            danbooruOnline: dependencies.danbooruOnline,
            translationCoordinator: dependencies.translationCoordinator,
            backgroundGuard: resolvedBackgroundGuard,
            recoveryStore: resolvedRecoveryStore
        )
        let galleryModel = GalleryModel(
            modelContainer: modelContainer,
            imageFiles: dependencies.imageFiles,
            tagCatalog: dependencies.tagCatalog,
            userDefaults: dependencies.isLive ? resolvedUserDefaults : nil
        )

        self.modelContainer = modelContainer
        self.settings = settingsModel
        self.generate = generateModel
        self.gallery = galleryModel
        self.recoveryStore = resolvedRecoveryStore
        self.localUpscalerModels = dependencies.localUpscalerModels
        self.localUpscalerEngine = dependencies.localUpscalerEngine
        self.appUserDefaults = resolvedUserDefaults
        self.usesLiveBackgroundGuard = dependencies.isLive
        self.isOnboardingPresented = !settingsModel.hasConfiguredActiveToken

        generateModel.onRequireOnboarding = { [weak self] in
            self?.isOnboardingPresented = true
        }
        generateModel.onOpenServerManagement = { [weak self] in
            self?.selectTab(.settings)
        }
        generateModel.onOpenLLMSettings = { [weak self] in
            self?.openLLMSettings()
        }
        generateModel.onOpenAIPromptSettings = { [weak self] in
            self?.openAIPromptSettings()
        }
        generateModel.onSaveImportedAsRecipe = { [weak self] draft in
            self?.stylePresetEditorDraft = draft
        }
        generateModel.onArtworkEmitted = { [weak self] emission in
            guard let self else { return }
            let matchingDims: [(width: Int, height: Int)]? =
                if let explicitDims = emission.resolvedDimensions,
                    explicitDims.count == emission.images.count
                {
                    explicitDims
                } else {
                    nil
                }
            self.gallery.ingestGeneratedImages(
                emission.images,
                params: emission.usedParams,
                stylePresetID: emission.stylePresetID,
                stylePresetName: emission.stylePresetName,
                stylePresetPrompt: emission.stylePresetPrompt,
                resolvedDimensions: matchingDims
            )
        }
        generateModel.onStylePresetRenamed = { [weak self] presetID, newName in
            self?.gallery.renameRecipeAttribution(id: presetID, to: newName)
        }
        generateModel.onPendingRecipeDeletionChanged = { [weak self] hiddenIDs in
            self?.gallery.setTemporarilyHiddenRecipeIDs(hiddenIDs)
        }
        generateModel.onStylePresetsPermanentlyDeleted = { [weak self] deletedIDs in
            self?.gallery.clearRecipeAttribution(for: deletedIDs)
        }
        galleryModel.onStorageMutated = { [weak self] in
            self?.settings.reloadStorageUsage()
        }
        settingsModel.onClearGalleryStorage = { [weak self] in
            self?.gallery.deleteAllRecords()
        }

        if dependencies.isLive {
            MetricKitDiagnosticsCollector.shared.start()
            BackgroundURLSessionTransport.shared.onOrphanFailure = { taskID in
                resolvedRecoveryStore.remove(taskID: taskID)
            }
            BackgroundURLSessionTransport.shared.onRecoveredResponse = { [weak self] taskID, data, response in
                await self?.handleRecoveredBackgroundResponse(
                    taskID: taskID,
                    responseData: data,
                    response: response
                )
            }
            // 将待恢复凭证磁盘扫描与后台 URLSession 重连移出冷启动首帧，同时保留延迟 20 秒后再 pruneExpired 的付费成图保护窗口
            Task {
                let hasPendingRecovery = await Self.hasPendingRecoveryMetadata(in: resolvedRecoveryStore)
                if hasPendingRecovery {
                    BackgroundURLSessionTransport.shared.reconnectIfNeeded()
                }
                try? await Task.sleep(for: .seconds(20))
                await Self.pruneExpiredRecoveryMetadata(in: resolvedRecoveryStore, maxAge: 86_400)
            }
        }
    }

    /// 进程曾被系统回收后，由后台 `URLSession` 重连并送达已完成响应时，解码成图并补录至图库。
    func handleRecoveredBackgroundResponse(
        taskID: String,
        responseData: Data,
        response: HTTPURLResponse
    ) async {
        let backgroundGuard: BackgroundExecutionGuard = usesLiveBackgroundGuard ? .live() : .noop()
        backgroundGuard.begin(name: "NovelNative.RecoverBackgroundImage")
        defer { backgroundGuard.end() }

        guard (200..<300).contains(response.statusCode), !responseData.isEmpty else {
            recoveryStore.remove(taskID: taskID)
            return
        }
        guard let metadata = recoveryStore.load(taskID: taskID) else {
            return
        }

        do {
            let remoteFetcher = settings.makeRemoteImageFetcher(forServerID: metadata.serverID)
            let images = try await recoveryStore.decodeRecoveredImages(
                from: responseData,
                isStreaming: metadata.isStreaming,
                remoteImageFetcher: remoteFetcher
            )
            guard !images.isEmpty else {
                recoveryStore.remove(taskID: taskID)
                return
            }
            var recoveredParams = metadata.params
            recoveredParams.outputFormat = images.first?.format ?? recoveredParams.outputFormat
            let ingestedIDs = await gallery.ingestGeneratedImagesAsync(
                images,
                params: recoveredParams,
                stylePresetID: metadata.stylePresetID,
                stylePresetName: metadata.stylePresetName,
                stylePresetPrompt: metadata.stylePresetPrompt
            )
            if !ingestedIDs.isEmpty {
                recoveryStore.remove(taskID: taskID)
                Log.network.notice("后台恢复补录成功，写入 \(ingestedIDs.count, privacy: .public) 张成图")
            } else {
                Log.network.error("后台恢复成图写盘或保存图库失败，保留恢复凭证以待重试")
            }
        } catch {
            recoveryStore.remove(taskID: taskID)
            Log.network.error("后台恢复响应解码失败: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    /// 程序化切换根级 Tab：先通知过渡协调器捕获当前页快照，使跨 Tab 跳转具备与点击底栏一致的平滑过渡。
    func selectTab(_ tab: AppTab) {
        let previousTab = selectedTab
        guard previousTab != tab else { return }
        cancelPendingGalleryImageLoads()
        onWillChangeTab?(previousTab, tab)
        selectedTab = tab
    }

    func dismissOnboarding() {
        isOnboardingPresented = false
    }

    var stylePresetEditorContext: StylePresetEditorContext {
        StylePresetEditorContext(
            imageFiles: gallery.imageFiles,
            recipeImageFiles: generate.recipeImageFiles,
            tagCatalog: generate.tagCatalog,
            llmSettings: settings.llm
        )
    }

    func openLLMSettings() {
        selectTab(.settings)
        settings.pendingSettingsDestination = .llmSettings
    }

    func openAIPromptSettings() {
        selectTab(.settings)
        settings.pendingSettingsDestination = .aiPromptSettings
    }

    func applySameStyleFromGallery(_ record: GalleryRecord) {
        let snapshot = gallery.decodedSnapshot(for: record)
        generate.applyGallerySnapshot(snapshot)
        selectTab(.generate)
    }

    func openRefineFromGallery(_ record: GalleryRecord) {
        openArtworkFromGallery(record, action: .refine)
    }

    func openArtworkFromGallery(_ record: GalleryRecord, action: GalleryArtworkCreationAction) {
        cancelPendingGalleryImageLoads()
        let snapshot = gallery.decodedSnapshot(for: record)
        let format = gallery.outputFormat(for: record)
        let fileName = record.fileName

        if let diskStore = gallery.imageFiles as? ApplicationSupportImageFileStore {
            openRefineGeneration &+= 1
            let generation = openRefineGeneration
            openRefineTask = Task { [weak self] in
                let data = await Self.loadDiskImageData(fileName: fileName, store: diskStore)
                guard !Task.isCancelled, let self, self.openRefineGeneration == generation else {
                    return
                }
                self.openRefineTask = nil
                guard let data, !data.isEmpty else {
                    self.gallery.presentError(String(localized: "无法读取作品原图"))
                    return
                }
                self.dispatchGalleryArtworkAction(
                    data: data,
                    format: format,
                    snapshot: snapshot,
                    action: action
                )
            }
            return
        }

        guard let data = gallery.loadImageData(for: record), !data.isEmpty else {
            gallery.presentError(String(localized: "无法读取作品原图"))
            return
        }
        dispatchGalleryArtworkAction(
            data: data,
            format: format,
            snapshot: snapshot,
            action: action
        )
    }

    private func dispatchGalleryArtworkAction(
        data: Data,
        format: ImageOutputFormat?,
        snapshot: GalleryGenerationSnapshot?,
        action: GalleryArtworkCreationAction
    ) {
        if case .replicateStyle(let includeArtistTags) = action {
            generate.replicateStyleFromReferenceImage(
                data,
                mode: nil,
                sourcePrompt: snapshot?.prompt,
                includeArtistTags: includeArtistTags
            )
            selectTab(.generate)
            return
        }

        generate.loadExternalImageForRefine(
            data: data,
            format: format,
            snapshot: snapshot,
            openRefineSheet: action == .refine
        )
        switch action {
        case .refine, .replicateStyle:
            break
        case .enhance:
            if generate.supportsImg2ImgForActiveServer {
                generate.activeSheet = .enhance
            } else {
                generate.presentActionAlert(String(localized: "当前服务不支持画面增强"))
            }
        case .inpaint:
            if generate.supportsImg2ImgForActiveServer {
                generate.openInpaintSession()
            } else {
                generate.presentActionAlert(String(localized: "当前服务不支持局部重绘"))
            }
        case .sketch:
            if generate.supportsImg2ImgForActiveServer {
                generate.openSketchCanvasForSelectedImage()
            } else {
                generate.presentActionAlert(String(localized: "当前服务不支持涂鸦与扩图"))
            }
        case .variations:
            if generate.supportsImg2ImgForActiveServer {
                generate.generateVariationsForSelectedImage()
            } else {
                generate.presentActionAlert(String(localized: "当前服务不支持生成变体"))
            }
        }
        selectTab(.generate)
    }

    @concurrent
    private static func loadDiskImageData(
        fileName: String,
        store: ApplicationSupportImageFileStore
    ) async -> Data? {
        try? store.loadImageData(fileName: fileName)
    }

    @concurrent
    private static func loadNormalizedDiskImageData(
        fileName: String,
        store: ApplicationSupportImageFileStore
    ) async -> (data: Data, isPreNormalized: Bool)? {
        guard let rawData = try? store.loadImageData(fileName: fileName), !rawData.isEmpty else {
            return nil
        }
        if let normalized = await ReferenceImageNormalizer.normalizePickedImageData(
            rawData,
            maxPixelDimension: Img2PromptModel.maxImagePixelDimension
        ), !normalized.isEmpty {
            return (normalized, true)
        }
        return (rawData, false)
    }

    private func cancelPendingGalleryImageLoads() {
        cancelPendingImg2PromptLoad()
        cancelPendingLocalUpscaleLoad()
        openRefineGeneration &+= 1
        openRefineTask?.cancel()
        openRefineTask = nil
    }

    private func cancelPendingImg2PromptLoad() {
        img2PromptLoadGeneration &+= 1
        img2PromptLoadTask?.cancel()
        img2PromptLoadTask = nil
    }

    func presentSaveStylePreset(from record: GalleryRecord) {
        cancelPendingGalleryImageLoads()
        let snapshot = gallery.decodedSnapshot(for: record)
        stylePresetEditorDraft = .fromGalleryRecord(record, snapshot: snapshot)
    }

    func presentImg2Prompt(
        imageData: Data,
        origin: Img2PromptRequestContext.Origin,
        isPreNormalized: Bool = false
    ) {
        guard !imageData.isEmpty else { return }
        cancelPendingGalleryImageLoads()
        activeRootModal = .img2Prompt(
            Img2PromptRequestContext(
                sourceImageData: imageData,
                origin: origin,
                hasExistingPositivePrompt: generate.isPositivePromptNonEmpty,
                isPreNormalized: isPreNormalized
            )
        )
    }

    func presentImg2Prompt(from record: GalleryRecord) {
        let fileName = record.fileName
        if let diskStore = gallery.imageFiles as? ApplicationSupportImageFileStore {
            cancelPendingImg2PromptLoad()
            let generation = img2PromptLoadGeneration
            img2PromptLoadTask = Task { [weak self] in
                let loaded = await Self.loadNormalizedDiskImageData(fileName: fileName, store: diskStore)
                guard !Task.isCancelled, let self, self.img2PromptLoadGeneration == generation else {
                    return
                }
                self.img2PromptLoadTask = nil
                guard self.activeRootModal == nil, self.selectedTab == .gallery else {
                    return
                }
                guard let loaded, !loaded.data.isEmpty else {
                    self.gallery.presentError(String(localized: "无法读取作品原图"))
                    return
                }
                self.presentImg2Prompt(
                    imageData: loaded.data,
                    origin: .gallery,
                    isPreNormalized: loaded.isPreNormalized
                )
            }
            return
        }

        guard activeRootModal == nil else { return }
        guard let data = gallery.loadImageData(for: record), !data.isEmpty else {
            gallery.presentError(String(localized: "无法读取作品原图"))
            return
        }
        presentImg2Prompt(imageData: data, origin: .gallery)
    }

    private func cancelPendingLocalUpscaleLoad() {
        localUpscaleLoadGeneration &+= 1
        localUpscaleLoadTask?.cancel()
        localUpscaleLoadTask = nil
    }

    func presentLocalUpscaleFromGenerate() {
        guard !generate.isGenerating, let selected = generate.phase.selectedImage, !selected.data.isEmpty else {
            return
        }
        cancelPendingGalleryImageLoads()
        let dims = generate.selectedImageDimensions
        let target = LocalUpscaleTarget(
            sourceData: selected.data,
            width: dims.width,
            height: dims.height,
            preferredOutputFormat: settings.defaultOutputFormat
        )
        let session = LocalUpscaleSessionModel(
            target: target,
            modelStore: localUpscalerModels,
            engine: localUpscalerEngine,
            userDefaults: appUserDefaults,
            backgroundGuard: usesLiveBackgroundGuard ? .live() : .noop()
        )
        activeRootModal = .localUpscale(session, .generateStage)
    }

    func presentLocalUpscale(from record: GalleryRecord) {
        let fileName = record.fileName
        if let diskStore = gallery.imageFiles as? ApplicationSupportImageFileStore {
            cancelPendingLocalUpscaleLoad()
            let generation = localUpscaleLoadGeneration
            localUpscaleLoadTask = Task { [weak self] in
                let data = await Self.loadDiskImageData(fileName: fileName, store: diskStore)
                guard !Task.isCancelled, let self, self.localUpscaleLoadGeneration == generation else {
                    return
                }
                self.localUpscaleLoadTask = nil
                guard self.activeRootModal == nil, self.selectedTab == .gallery else {
                    return
                }
                guard let data, !data.isEmpty else {
                    self.gallery.presentError(String(localized: "无法读取作品原图"))
                    return
                }
                self.presentLocalUpscaleModal(sourceData: data, record: record)
            }
            return
        }

        guard activeRootModal == nil else { return }
        guard let data = gallery.loadImageData(for: record), !data.isEmpty else {
            gallery.presentError(String(localized: "无法读取作品原图"))
            return
        }
        presentLocalUpscaleModal(sourceData: data, record: record)
    }

    func handleLocalUpscaleCompleted(_ output: LocalUpscaleOutput, origin: LocalUpscaleOrigin) {
        localUpscaleCompletionFeedbackCount += 1
        Task {
            await settings.localUpscaleModels.refreshStatuses()
        }
        switch origin {
        case .generateStage:
            generate.acceptLocalUpscaledImage(output)
        case .galleryRecord(let sourceRecord):
            gallery.ingestLocalUpscaledImage(output, sourceRecord: sourceRecord)
        }
    }

    private func presentLocalUpscaleModal(sourceData: Data, record: GalleryRecord) {
        let dims = DataImageView.pixelDimensions(from: sourceData) ?? (record.width, record.height)
        let target = LocalUpscaleTarget(
            sourceData: sourceData,
            width: dims.0,
            height: dims.1,
            preferredOutputFormat: settings.defaultOutputFormat
        )
        let session = LocalUpscaleSessionModel(
            target: target,
            modelStore: localUpscalerModels,
            engine: localUpscalerEngine,
            userDefaults: appUserDefaults,
            backgroundGuard: usesLiveBackgroundGuard ? .live() : .noop()
        )
        activeRootModal = .localUpscale(session, .galleryRecord(record))
    }

    func handleImg2PromptOutcome(
        _ outcome: Img2PromptSheetOutcome,
        origin: Img2PromptRequestContext.Origin
    ) {
        switch outcome {
        case .applyPrompt(let prompt, let replace):
            generate.applyImg2PromptResult(prompt, replace: replace)
            if origin == .gallery {
                selectTab(.generate)
            }
        case .saveAsRecipe(let tags, let coverImageData):
            stylePresetEditorDraft = .fromImg2Prompt(
                tags: tags,
                coverImageData: coverImageData
            )
        case .openLLMSettings:
            openLLMSettings()
        case .openAIPromptSettings:
            openAIPromptSettings()
        }
    }

    func saveStylePresetFromGallery(_ draft: StylePresetDraft) {
        generate.saveStylePreset(draft: draft, activate: draft.activateAfterSave)
    }

    func applyStylePresetAndGoToGenerate(_ id: UUID) {
        generate.selectStylePreset(id)
        selectTab(.generate)
    }

    /// 处理通过「用 NovelNative 打开」传入的 `.naiv4vibe`、`.naiv4vibebundle` 或 PNG 配方分享卡。
    func handleIncomingFileURL(_ url: URL) {
        cancelPendingImg2PromptLoad()
        incomingURLTask?.cancel()
        incomingURLTask = Task { [weak self] in
            guard let self else { return }
            do throws(RecipeAndVibeImportLoader.ImportError) {
                let result = try await RecipeAndVibeImportLoader.loadForRecipeTab(fromSecurityScopedURL: url)
                guard !Task.isCancelled else { return }
                switch result {
                case .recipeCard(let payload):
                    self.selectTab(.recipe)
                    self.stylePresetEditorDraft = .fromRecipeCardPayload(payload)
                case .vibeDocument(let document, let suggestedName):
                    self.pendingOpenedVibeDocument = PendingOpenedVibeDocument(
                        document: document,
                        suggestedName: suggestedName
                    )
                case .imageMetadata(let metadata, let previewData):
                    self.selectTab(.recipe)
                    self.stylePresetEditorDraft = .fromImportedMetadata(
                        metadata,
                        coverImageData: previewData
                    )
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.incomingURLAlertMessage = RecipeAndVibeImportLoader.userFacingMessage(for: error)
            }
        }
    }

    func importPendingVibeToReferences() {
        guard let pending = pendingOpenedVibeDocument else { return }
        pendingOpenedVibeDocument = nil
        generate.importVibeDocumentToReferences(pending.document)
        selectTab(.generate)
    }

    func importPendingVibeAsNewRecipe() {
        cancelPendingImg2PromptLoad()
        guard let pending = pendingOpenedVibeDocument else { return }
        pendingOpenedVibeDocument = nil
        selectTab(.recipe)
        let draft = StylePresetDraft.fromVibeDocument(
            pending.document,
            suggestedName: pending.suggestedName
        )
        deferredSheetTask?.cancel()
        // 避开 Alert 退场与 Sheet 弹出的同帧窗口呈现冲突
        deferredSheetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(240))
            guard !Task.isCancelled, let self else { return }
            self.stylePresetEditorDraft = draft
            self.deferredSheetTask = nil
        }
    }

    @concurrent
    private static func hasPendingRecoveryMetadata(in store: PendingGenerationRecoveryStore) async -> Bool {
        !store.loadAll().isEmpty
    }

    @concurrent
    private static func pruneExpiredRecoveryMetadata(
        in store: PendingGenerationRecoveryStore,
        maxAge: TimeInterval
    ) async {
        store.pruneExpired(maxAge: maxAge)
    }

    private static func makeIsolatedUserDefaults() -> UserDefaults {
        UserDefaults(suiteName: "com.incohua.novelnative.nonlive.\(UUID().uuidString)") ?? .standard
    }
}
