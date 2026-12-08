import Foundation
import NovelCore
import Synchronization
import Testing

@testable import NovelNative

@MainActor
struct Img2PromptModelTests {
    nonisolated private static let sampleJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46])
    nonisolated private static let normalizedJPEG = Data([0xFF, 0xD8, 0xFF, 0xDB, 0x00, 0x43, 0x00, 0x08])

    @Test("反推流程缓存压缩图片，切换预设或视觉模型重跑零重复转码，并按视觉槽位优先路由")
    func cachesNormalizedImageAcrossPresetAndModelSwitches() async throws {
        let credentials = InMemoryCredentialStore()
        let textProfile = try LLMProfile.validated(
            name: "主力文本",
            baseURLString: "https://api.example.com/v1",
            modelID: "deepseek-chat"
        )
        let visionProfile = try LLMProfile.validated(
            name: "视觉专用",
            baseURLString: "https://api.example.com/v1",
            modelID: "gpt-4o-mini"
        )
        try credentials.setToken("sk-text", for: textProfile.id)
        try credentials.setToken("sk-vision", for: visionProfile.id)

        let profileStore = InMemoryLLMProfileStore(
            profiles: [textProfile, visionProfile],
            activeProfileID: textProfile.id,
            visionProfileID: visionProfile.id
        )
        let stylePreset = try AIPromptPreset.validated(
            name: "仅提取画风",
            kind: .img2Prompt,
            systemPrompt: "Only output artistic style tags."
        )
        let promptStore = InMemoryAIPromptStore(
            configuration: AIPromptConfiguration(presets: [stylePreset])
        )
        let service = Img2PromptStubLLMService { _, systemPrompt, profile in
            if systemPrompt == stylePreset.systemPrompt {
                return "watercolor aesthetic, dreamy lighting, blue eyes"
            }
            if profile.id == textProfile.id {
                return "1girl, smile"
            }
            return "1girl, sole female, sailor uniform, rainy neon street"
        }

        let llm = TestModelFactory.makeLLMSettingsModel(
            credentials: credentials,
            profileStore: profileStore,
            promptStore: promptStore,
            service: service
        )
        llm.load()

        let normalizeCount = Mutex(0)
        let model = Img2PromptModel(
            sourceImageData: Self.sampleJPEG,
            llm: llm,
            tagCatalog: InMemoryTagCatalogRepository.previewSample(),
            imageNormalizer: { _, maxDimension in
                #expect(maxDimension == Img2PromptModel.maxImagePixelDimension)
                normalizeCount.withLock { $0 += 1 }
                return Self.normalizedJPEG
            }
        )

        #expect(model.selectedProfileID == visionProfile.id)
        model.startIfNeeded()
        try await waitUntil { !model.isRunning && model.phase != .idle }

        // 首次应路由至视觉专用槽位、压缩完成后立即释放原始大图引用，并校准别名 + 保留词库外短语
        #expect(service.capturedProfileIDs == [visionProfile.id])
        #expect(normalizeCount.withLock { $0 } == 1)
        #expect(!model.hasPendingRawSourceImage)
        #expect(model.candidates.map(\.displayTag) == ["1girl", "serafuku", "rainy neon street"])
        #expect(model.selectedDisplayTags == ["1girl", "serafuku", "rainy neon street"])

        // 一键「仅标准词」剔除词库外自由短语
        #expect(model.hasUnmatchedCandidates)
        model.selectCatalogMatchedOnly()
        #expect(model.selectedDisplayTags == ["1girl", "serafuku"])
        #expect(model.composedPromptString == "1girl, serafuku")

        // 切换至自定义看图反推预设：复用已压缩字节，不再调用 imageNormalizer
        model.selectPreset(stylePreset.id)
        try await waitUntil { !model.isRunning }
        #expect(normalizeCount.withLock { $0 } == 1)
        #expect(service.capturedSystemPrompts.last == stylePreset.systemPrompt)
        #expect(model.candidates.map(\.displayTag) == ["watercolor aesthetic", "dreamy lighting", "blue eyes"])

        // 切换至另一个模型配置：依然复用压缩缓存
        model.selectProfile(textProfile.id)
        try await waitUntil { !model.isRunning }
        #expect(normalizeCount.withLock { $0 } == 1)
        #expect(service.capturedProfileIDs.last == textProfile.id)

        // 预规整输入直接跳过压缩，零次调用 imageNormalizer 且不持有待释放原图
        let preNormalizedCount = Mutex(0)
        let preNormalizedModel = Img2PromptModel(
            sourceImageData: Self.normalizedJPEG,
            isPreNormalized: true,
            llm: llm,
            tagCatalog: InMemoryTagCatalogRepository.previewSample(),
            imageNormalizer: { _, _ in
                preNormalizedCount.withLock { $0 += 1 }
                return Self.normalizedJPEG
            }
        )
        #expect(!preNormalizedModel.hasPendingRawSourceImage)
        preNormalizedModel.startIfNeeded()
        try await waitUntil { !preNormalizedModel.isRunning }
        #expect(preNormalizedCount.withLock { $0 } == 0)
        #expect(!preNormalizedModel.candidates.isEmpty)
    }

    @Test("中途切换模型：即便旧请求忽略取消晚于新请求返回，activeRunID 守卫依然拦截乱序回写")
    func switchingModelCancelsStaleRunAndPreventsRace() async throws {
        let credentials = InMemoryCredentialStore()
        let slowProfile = try LLMProfile.validated(
            name: "慢速视觉模型",
            baseURLString: "https://api.example.com/v1",
            modelID: "vision-slow"
        )
        let fastProfile = try LLMProfile.validated(
            name: "快速视觉模型",
            baseURLString: "https://api.example.com/v1",
            modelID: "vision-fast"
        )
        try credentials.setToken("sk-slow", for: slowProfile.id)
        try credentials.setToken("sk-fast", for: fastProfile.id)

        let profileStore = InMemoryLLMProfileStore(
            profiles: [slowProfile, fastProfile],
            activeProfileID: slowProfile.id
        )
        // 使用忽略取消的非协作门闸，专门验证 activeRunID 守卫能彻底阻断晚到旧结果覆写新态
        let slowGate = Img2PromptAsyncGate(ignoreCancellation: true)
        let service = Img2PromptStubLLMService { _, _, profile in
            if profile.id == slowProfile.id {
                await slowGate.signalStarted()
                try await slowGate.waitForRelease()
                return "stale old tag"
            }
            return "1girl, silver hair"
        }

        let llm = TestModelFactory.makeLLMSettingsModel(
            credentials: credentials,
            profileStore: profileStore,
            service: service
        )
        llm.load()

        let model = Img2PromptModel(
            sourceImageData: Self.sampleJPEG,
            llm: llm,
            tagCatalog: InMemoryTagCatalogRepository.previewSample(),
            imageNormalizer: { _, _ in Self.normalizedJPEG }
        )

        model.startIfNeeded()
        await slowGate.waitUntilStarted()

        // 首次请求尚未返回时切换至快速模型
        model.selectProfile(fastProfile.id)
        try await waitUntil { !model.isRunning }
        #expect(model.candidates.map(\.displayTag) == ["1girl", "silver hair"])

        // 放行旧请求后结果不得覆盖新状态
        await slowGate.release()
        try await Task.sleep(for: .milliseconds(30))
        #expect(model.candidates.map(\.displayTag) == ["1girl", "silver hair"])
    }

    @Test("未配置 AI 模型与模型不支持视觉识别分别进入精确 FailureKind 引导状态")
    func handlesUnconfiguredAndVisionNotSupportedErrors() async throws {
        let emptyLLM = TestModelFactory.makeLLMSettingsModel()
        emptyLLM.load()

        let normalizeCount = Mutex(0)
        let unconfiguredModel = Img2PromptModel(
            sourceImageData: Self.sampleJPEG,
            llm: emptyLLM,
            tagCatalog: InMemoryTagCatalogRepository.previewSample(),
            imageNormalizer: { _, _ in
                normalizeCount.withLock { $0 += 1 }
                return Self.normalizedJPEG
            }
        )
        unconfiguredModel.startIfNeeded()
        if case .failed(_, let kind) = unconfiguredModel.phase {
            #expect(kind == .unconfiguredLLM)
        } else {
            Issue.record("预期进入 .unconfiguredLLM 失败态，实际为 \(unconfiguredModel.phase)")
        }
        #expect(normalizeCount.withLock { $0 } == 0)

        let credentials = InMemoryCredentialStore()
        let textOnlyProfile = try LLMProfile.validated(
            name: "纯文本模型",
            baseURLString: "https://api.example.com/v1",
            modelID: "deepseek-reasoner"
        )
        try credentials.setToken("sk-text-only", for: textOnlyProfile.id)
        let failingService = Img2PromptStubLLMService { _, _, _ in
            throw LLMError.visionNotSupported
        }
        let llm = TestModelFactory.makeLLMSettingsModel(
            credentials: credentials,
            profileStore: InMemoryLLMProfileStore(
                profiles: [textOnlyProfile],
                activeProfileID: textOnlyProfile.id
            ),
            service: failingService
        )
        llm.load()

        let visionFailModel = Img2PromptModel(
            sourceImageData: Self.sampleJPEG,
            llm: llm,
            tagCatalog: InMemoryTagCatalogRepository.previewSample(),
            imageNormalizer: { _, _ in Self.normalizedJPEG }
        )
        visionFailModel.startIfNeeded()
        try await waitUntil { !visionFailModel.isRunning }

        if case .failed(let message, let kind) = visionFailModel.phase {
            #expect(kind == .visionNotSupported)
            #expect(message == APIErrorMessage.message(forLLMError: .visionNotSupported))
        } else {
            Issue.record("预期进入 .visionNotSupported 失败态，实际为 \(visionFailModel.phase)")
        }
    }

    @Test("标签合并去重追加、替换正向与单步撤销闭环及配方工厂转换")
    func appliesImg2PromptToGenerateWithUndoAndBuildsRecipeDraft() {
        let model = TestModelFactory.makeGenerateModel()
        model.positivePrompt = "1girl, silver hair"

        // 追加模式：自动去重已有标签并记入单步撤销
        model.applyImg2PromptResult("1girl, silver_hair, serafuku, smile", replace: false)
        #expect(model.positivePrompt == "1girl, silver hair, serafuku, smile")
        #expect(model.canUndoMagicPrompt)

        model.undoMagicPrompt()
        #expect(model.positivePrompt == "1girl, silver hair")
        #expect(!model.canUndoMagicPrompt)

        // 替换模式：整段替换并支持单步撤销
        model.applyImg2PromptResult("solo, blue eyes, starry sky", replace: true)
        #expect(model.positivePrompt == "solo, blue eyes, starry sky")
        #expect(model.canUndoMagicPrompt)
        model.undoMagicPrompt()
        #expect(model.positivePrompt == "1girl, silver hair")

        // 存为配方工厂
        let draft = StylePresetDraft.fromImg2Prompt(
            tags: ["1girl", "silver hair", "1GIRL", "serafuku"],
            coverImageData: Self.normalizedJPEG
        )
        #expect(draft.sourceTags == ["1girl", "silver hair", "serafuku"])
        #expect(draft.positivePrompt == "1girl, silver hair, serafuku")
        #expect(draft.coverImageData == Self.normalizedJPEG)
        #expect(draft.activateAfterSave)
    }

    @Test("AppModel 跨 Tab 协同：图库反推回填生成页切 Tab、存为配方与跳转设置")
    func appModelRoutesImg2PromptOutcomesAcrossTabs() {
        let app = TestModelFactory.makeAppModel()
        app.selectTab(.gallery)
        app.generate.positivePrompt = "masterpiece"

        app.handleImg2PromptOutcome(
            .applyPrompt("1girl, serafuku", replace: false),
            origin: .gallery
        )
        #expect(app.generate.positivePrompt == "masterpiece, 1girl, serafuku")
        #expect(app.selectedTab == .generate)

        app.handleImg2PromptOutcome(
            .saveAsRecipe(tags: ["1girl", "serafuku"], coverImageData: Self.normalizedJPEG),
            origin: .generate
        )
        #expect(app.stylePresetEditorDraft?.positivePrompt == "1girl, serafuku")
        #expect(app.stylePresetEditorDraft?.coverImageData == Self.normalizedJPEG)

        app.handleImg2PromptOutcome(.openAIPromptSettings, origin: .generate)
        #expect(app.selectedTab == .settings)
        #expect(app.settings.pendingSettingsDestination == .aiPromptSettings)

        app.handleImg2PromptOutcome(.openLLMSettings, origin: .generate)
        #expect(app.selectedTab == .settings)
        #expect(app.settings.pendingSettingsDestination == .llmSettings)

        // 单一 RootModal 互斥：写入 stylePresetEditorDraft 与 activeImg2PromptContext 严格互斥不并存
        app.presentImg2Prompt(imageData: Self.normalizedJPEG, origin: .generate, isPreNormalized: true)
        #expect(app.activeImg2PromptContext != nil)
        #expect(app.stylePresetEditorDraft == nil)
        app.stylePresetEditorDraft = .newBlank()
        #expect(app.stylePresetEditorDraft != nil)
        #expect(app.activeImg2PromptContext == nil)

        // VibeSourceItem 反推图像优先取高清源图，纯编码条目回退缩略图
        let highRes = Data([0x89, 0x50, 0x4E, 0x47, 0x01])
        let thumb = Data([0xFF, 0xD8, 0xFF, 0x02])
        let bothItem = VibeSourceItem(sourceImageData: highRes, thumbnailData: thumb)
        #expect(bothItem.previewImageData == thumb)
        #expect(bothItem.analysisImageData == highRes)
        let encodingOnlyItem = VibeSourceItem(sourceImageData: nil, thumbnailData: thumb)
        #expect(encodingOnlyItem.analysisImageData == thumb)
    }

    private func waitUntil(
        timeout: Duration = .seconds(2),
        condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now >= deadline {
                Issue.record("等待异步状态完成超时")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

private actor Img2PromptAsyncGate {
    private let ignoreCancellation: Bool
    private var started = false
    private var startContinuations: [CheckedContinuation<Void, Never>] = []
    private var released = false
    private var releaseContinuations: [CheckedContinuation<Void, any Error>] = []

    init(ignoreCancellation: Bool = false) {
        self.ignoreCancellation = ignoreCancellation
    }

    func signalStarted() {
        started = true
        for continuation in startContinuations {
            continuation.resume()
        }
        startContinuations.removeAll()
    }

    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { continuation in
            startContinuations.append(continuation)
        }
    }

    func waitForRelease() async throws {
        if released { return }
        if ignoreCancellation {
            try await withCheckedThrowingContinuation { continuation in
                if released {
                    continuation.resume()
                } else {
                    releaseContinuations.append(continuation)
                }
            }
            return
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if released {
                    continuation.resume()
                } else {
                    releaseContinuations.append(continuation)
                }
            }
        } onCancel: {
            Task { await self.cancelWaiters() }
        }
    }

    func release() {
        released = true
        for continuation in releaseContinuations {
            continuation.resume()
        }
        releaseContinuations.removeAll()
    }

    private func cancelWaiters() {
        for continuation in releaseContinuations {
            continuation.resume(throwing: CancellationError())
        }
        releaseContinuations.removeAll()
    }
}

private nonisolated final class Img2PromptStubLLMService: LLMService, Sendable {
    typealias ReverseHandler = @Sendable (LLMImageInput, String, LLMProfile) async throws -> String

    private let handler: ReverseHandler
    private let recordedProfileIDs = Mutex<[UUID]>([])
    private let recordedSystemPrompts = Mutex<[String]>([])

    init(handler: @escaping ReverseHandler) {
        self.handler = handler
    }

    var capturedProfileIDs: [UUID] {
        recordedProfileIDs.withLock { $0 }
    }

    var capturedSystemPrompts: [String] {
        recordedSystemPrompts.withLock { $0 }
    }

    func fetchModels(profile: LLMProfile, apiKey: String) async throws(LLMError) -> [String] {
        [profile.modelID]
    }

    func testConnection(profile: LLMProfile, apiKey: String) async throws(LLMError) -> TimeInterval {
        0.05
    }

    func transformPrompt(
        _ prompt: String,
        action: LLMPromptAction,
        isNegative: Bool,
        profile: LLMProfile,
        apiKey: String
    ) async throws(LLMError) -> String {
        prompt
    }

    func transformPrompt(
        _ prompt: String,
        systemPrompt: String,
        profile: LLMProfile,
        apiKey: String
    ) async throws(LLMError) -> String {
        prompt
    }

    func transformPromptWithCustomInstruction(
        _ prompt: String,
        instruction: String,
        isNegative: Bool,
        profile: LLMProfile,
        apiKey: String
    ) async throws(LLMError) -> String {
        prompt
    }

    func reversePrompt(
        from image: LLMImageInput,
        systemPrompt: String,
        profile: LLMProfile,
        apiKey: String
    ) async throws(LLMError) -> String {
        recordedProfileIDs.withLock { $0.append(profile.id) }
        recordedSystemPrompts.withLock { $0.append(systemPrompt) }
        do {
            return try await handler(image, systemPrompt, profile)
        } catch let error as LLMError {
            throw error
        } catch is CancellationError {
            throw .cancelled
        } catch {
            throw .requestFailed(statusCode: nil)
        }
    }

    func translateChineseToEnglish(
        _ text: String,
        profile: LLMProfile,
        apiKey: String
    ) async throws(LLMError) -> String {
        text
    }
}
