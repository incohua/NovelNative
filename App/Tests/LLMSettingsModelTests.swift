import Foundation
import NovelCore
import Synchronization
import Testing

@testable import NovelNative

@MainActor
struct LLMSettingsModelTests {
    @Test("AI 模型多配置增删改查：密钥仅进钥匙串、支持拉取模型与连接测试")
    func llmProfileManagementAndModelFetch() async throws {
        let credentials = InMemoryCredentialStore()
        let llmStore = InMemoryLLMProfileStore()
        let stubLLM = LLMSettingsStubService(
            models: ["deepseek-chat", "deepseek-reasoner"],
            latency: 0.12
        )
        let model = TestModelFactory.makeLLMSettingsModel(
            credentials: credentials,
            profileStore: llmStore,
            service: stubLLM
        )
        model.load()
        #expect(!model.hasConfiguredActiveLLM)

        var draft = LLMProfileDraft.newProfile()
        draft.name = "DeepSeek"
        draft.baseURLString = "https://api.deepseek.com"
        draft.apiKey = "  sk-secret-key  "
        draft.temperature = 0.4
        draft.maxTokens = 768

        let fetched = await model.fetchModels(for: draft)
        #expect(fetched)
        #expect(model.fetchedModels == ["deepseek-chat", "deepseek-reasoner"])

        draft.modelID = "deepseek-chat"
        await model.testConnection(for: draft)
        if case .succeeded(let ms) = model.connectionTestResult {
            #expect(ms >= 1)
        } else {
            Issue.record("预期 LLM 连接测试成功")
        }

        #expect(model.saveDraft(draft))
        #expect(model.hasConfiguredActiveLLM)
        #expect(model.activeProfile?.baseURLString == "https://api.deepseek.com/v1")
        #expect(model.activeProfile?.temperature == 0.4)
        #expect(model.activeProfile?.maxTokens == 768)
        #expect(try credentials.token(for: draft.id) == "sk-secret-key")

        model.deleteProfile(id: draft.id)
        #expect(!model.hasConfiguredActiveLLM)
        #expect(try credentials.token(for: draft.id) == nil)
    }

    @Test("旧版 LLMProfile.customSystemPrompt 首次加载一次性无损迁移为全局预设且不重复")
    func migratesLegacyCustomSystemPromptsOnce() throws {
        let deepSeek = LLMProfile(
            name: "DeepSeek",
            baseURLString: "https://api.deepseek.com/v1",
            modelID: "deepseek-chat",
            customSystemPrompt: "  Always output concise Danbooru tags.  "
        )
        let duplicatePromptProfile = LLMProfile(
            name: "Backup",
            baseURLString: "https://api.openai.com/v1",
            modelID: "gpt-4o-mini",
            customSystemPrompt: "Always output concise Danbooru tags."
        )
        let profileStore = InMemoryLLMProfileStore(
            profiles: [deepSeek, duplicatePromptProfile],
            activeProfileID: deepSeek.id
        )
        let promptStore = InMemoryAIPromptStore()
        let model = TestModelFactory.makeLLMSettingsModel(
            profileStore: profileStore,
            promptStore: promptStore
        )

        model.load()
        #expect(model.promptConfiguration.hasMigratedLegacyProfilePrompts)
        #expect(model.textTransformPresets.count == 1)
        #expect(model.textTransformPresets.first?.name == String(localized: "\("DeepSeek") 系统指令"))
        #expect(model.textTransformPresets.first?.systemPrompt == "Always output concise Danbooru tags.")
        #expect(try profileStore.profiles().allSatisfy { $0.customSystemPrompt.isEmpty })

        // 二次加载保持幂等，不重复生成预设
        model.load()
        #expect(model.textTransformPresets.count == 1)
    }

    @Test("内置场景覆写、自定义预设增删排与跨模型共享互不干扰")
    func scenarioOverridesPresetsAndCrossProfilePersistence() async throws {
        let profileA = LLMProfile(
            name: "DeepSeek",
            baseURLString: "https://api.deepseek.com/v1",
            modelID: "deepseek-chat"
        )
        let profileB = LLMProfile(
            name: "OpenAI",
            baseURLString: "https://api.openai.com/v1",
            modelID: "gpt-4o-mini"
        )
        let credentials = InMemoryCredentialStore(
            tokens: [profileA.id: "sk-a", profileB.id: "sk-b"]
        )
        let profileStore = InMemoryLLMProfileStore(
            profiles: [profileA, profileB],
            activeProfileID: profileA.id
        )
        let promptStore = InMemoryAIPromptStore()
        let stubLLM = LLMSettingsStubService(models: [], latency: 0.05)
        let model = TestModelFactory.makeLLMSettingsModel(
            credentials: credentials,
            profileStore: profileStore,
            promptStore: promptStore,
            service: stubLLM
        )
        model.load()

        model.setScenarioOverride("Custom refine instruction", for: .refine)
        #expect(model.promptConfiguration.isOverridden(.refine))
        #expect(!model.promptConfiguration.isOverridden(.generate))

        #expect(
            model.savePreset(id: nil, name: "厚涂光影", kind: .textTransform, systemPrompt: "Painterly oil lighting.")
                == nil)
        #expect(
            model.savePreset(id: nil, name: "赛博霓虹", kind: .textTransform, systemPrompt: "Cyberpunk neon rain.") == nil)
        #expect(model.savePreset(id: nil, name: "仅画风反推", kind: .img2Prompt, systemPrompt: "Style tags only.") == nil)
        #expect(model.savePreset(id: nil, name: " ", kind: .textTransform, systemPrompt: "Valid") != nil)

        #expect(model.textTransformPresets.map(\.name) == ["厚涂光影", "赛博霓虹"])
        #expect(model.img2PromptPresets.map(\.name) == ["仅画风反推"])

        // 分组内重排不影响另一分类预设
        model.movePresets(kind: .textTransform, from: IndexSet(integer: 1), to: 0)
        #expect(model.textTransformPresets.map(\.name) == ["赛博霓虹", "厚涂光影"])
        #expect(model.img2PromptPresets.map(\.name) == ["仅画风反推"])

        // 切换主力模型后所有指令覆写与预设均完整保留
        model.selectProfile(profileB.id)
        #expect(model.activeProfile?.id == profileB.id)
        #expect(model.promptConfiguration.isOverridden(.refine))
        #expect(model.textTransformPresets.count == 2)

        // 验证执行时分别发送对应场景覆写、默认指令与自定义预设
        _ = try await model.transformPrompt("1girl", request: .builtIn(.refine), isNegative: false)
        #expect(stubLLM.lastSystemPrompt == "Custom refine instruction")

        _ = try await model.transformPrompt("1girl", request: .builtIn(.generate), isNegative: false)
        #expect(stubLLM.lastSystemPrompt == AIPromptScenario.generate.defaultSystemPrompt(isNegative: false))

        let firstPreset = try #require(model.textTransformPresets.first)
        _ = try await model.transformPrompt("1girl", request: .preset(firstPreset), isNegative: false)
        #expect(stubLLM.lastSystemPrompt == "Cyberpunk neon rain.")

        model.resetScenarioOverride(for: .refine)
        #expect(!model.promptConfiguration.isOverridden(.refine))
        model.deletePreset(id: firstPreset.id)
        #expect(model.textTransformPresets.map(\.name) == ["厚涂光影"])
    }

    @Test("视觉反推模型槽位可独立指定、支持临时覆盖且删除时自动回退主力模型")
    func visionProfileSlotRoutingAndDeletionFallback() {
        let textProfile = LLMProfile(
            name: "DeepSeek",
            baseURLString: "https://api.deepseek.com/v1",
            modelID: "deepseek-chat"
        )
        let visionProfile = LLMProfile(
            name: "GPT-4o",
            baseURLString: "https://api.openai.com/v1",
            modelID: "gpt-4o"
        )
        let credentials = InMemoryCredentialStore(
            tokens: [textProfile.id: "sk-text", visionProfile.id: "sk-vision"]
        )
        let profileStore = InMemoryLLMProfileStore(
            profiles: [textProfile, visionProfile],
            activeProfileID: textProfile.id
        )
        let model = TestModelFactory.makeLLMSettingsModel(
            credentials: credentials,
            profileStore: profileStore
        )
        model.load()

        #expect(model.visionProfileID == nil)
        #expect(model.activeVisionCredentials()?.profile.id == textProfile.id)

        model.selectVisionProfile(visionProfile.id)
        #expect(model.visionProfileID == visionProfile.id)
        #expect(model.activeVisionCredentials()?.profile.id == visionProfile.id)
        #expect(model.activeVisionCredentials(preferredProfileID: textProfile.id)?.profile.id == textProfile.id)

        model.deleteProfile(id: visionProfile.id)
        #expect(model.visionProfileID == nil)
        #expect(model.activeVisionCredentials()?.profile.id == textProfile.id)
    }

    @Test("临时自定义指令历史去重、最近优先且上限 5 条并支持清空")
    func recentCustomInstructionHistoryCapAndClear() {
        let defaults = TestModelFactory.makeTestUserDefaults()
        let model = TestModelFactory.makeLLMSettingsModel(userDefaults: defaults)
        model.load()

        for index in 1...6 {
            model.recordRecentCustomInstruction("指令 \(index)")
        }
        #expect(model.recentCustomInstructions == ["指令 6", "指令 5", "指令 4", "指令 3", "指令 2"])

        model.recordRecentCustomInstruction("  指令 3  ")
        #expect(model.recentCustomInstructions == ["指令 3", "指令 6", "指令 5", "指令 4", "指令 2"])

        // 模拟重新启动恢复历史
        let reloaded = TestModelFactory.makeLLMSettingsModel(userDefaults: defaults)
        reloaded.load()
        #expect(reloaded.recentCustomInstructions == ["指令 3", "指令 6", "指令 5", "指令 4", "指令 2"])

        reloaded.clearRecentCustomInstructions()
        #expect(reloaded.recentCustomInstructions.isEmpty)
    }

    @Test("同名模型迁移自动生成不重名预设，且不同类别预设互不误去重；写盘失败可幂等重试")
    func migrationHandlesDuplicateNamesCrossKindAndFailureRecovery() throws {
        let profile1 = LLMProfile(
            name: "DeepSeek",
            baseURLString: "https://api.deepseek.com/v1",
            modelID: "deepseek-chat",
            customSystemPrompt: "Shared prompt text."
        )
        let profile2 = LLMProfile(
            name: "DeepSeek",
            baseURLString: "https://api.deepseek.com/v1",
            modelID: "deepseek-reasoner",
            customSystemPrompt: "Second distinct prompt."
        )
        let failingProfileStore = FlakyLLMProfileStore(profiles: [profile1, profile2], failNextSave: true)
        let existingVisionPreset = AIPromptPreset(
            name: "视觉同文预设",
            kind: .img2Prompt,
            systemPrompt: "Shared prompt text."
        )
        let promptStore = InMemoryAIPromptStore(
            configuration: AIPromptConfiguration(
                presets: [existingVisionPreset],
                hasMigratedLegacyProfilePrompts: false
            )
        )
        let model = TestModelFactory.makeLLMSettingsModel(
            profileStore: failingProfileStore,
            promptStore: promptStore
        )

        // 首次加载：保存 profiles 失败时，迁移标记保持 false，不丢旧数据
        let expectedFirst = String(localized: "\("DeepSeek") 系统指令")
        let expectedSecond = "\(expectedFirst) 2"
        model.load()
        #expect(!model.promptConfiguration.hasMigratedLegacyProfilePrompts)
        #expect(model.textTransformPresets.map(\.name) == [expectedFirst, expectedSecond])
        #expect(model.img2PromptPresets.count == 1)

        // 二次加载恢复可写：幂等重试，不重复创建预设并最终完成清理与置位
        model.load()
        #expect(model.promptConfiguration.hasMigratedLegacyProfilePrompts)
        #expect(model.textTransformPresets.map(\.name) == [expectedFirst, expectedSecond])
        #expect(try failingProfileStore.profiles().allSatisfy { $0.customSystemPrompt.isEmpty })
    }

    @Test("交错混合预设组内前后重排保持另一分类稳定，且持久化失败暴露 promptErrorMessage")
    func interleavedMovePresetsAndPersistenceFailureSurfacing() {
        let t0 = AIPromptPreset(name: "T0", kind: .textTransform, systemPrompt: "t0")
        let v0 = AIPromptPreset(name: "V0", kind: .img2Prompt, systemPrompt: "v0")
        let t1 = AIPromptPreset(name: "T1", kind: .textTransform, systemPrompt: "t1")
        let v1 = AIPromptPreset(name: "V1", kind: .img2Prompt, systemPrompt: "v1")
        let t2 = AIPromptPreset(name: "T2", kind: .textTransform, systemPrompt: "t2")
        let promptStore = FailingAIPromptStore(
            configuration: AIPromptConfiguration(
                presets: [t0, v0, t1, v1, t2],
                hasMigratedLegacyProfilePrompts: true
            )
        )
        let profile = LLMProfile(
            name: "DeepSeek",
            baseURLString: "https://api.deepseek.com/v1",
            modelID: "deepseek-chat"
        )
        let model = TestModelFactory.makeLLMSettingsModel(
            profileStore: InMemoryLLMProfileStore(profiles: [profile], activeProfileID: profile.id),
            promptStore: promptStore
        )
        model.load()

        // 向后拖动：T0 移到末尾（destination = 3）
        #expect(model.movePresets(kind: .textTransform, from: IndexSet(integer: 0), to: 3))
        #expect(model.textTransformPresets.map(\.name) == ["T1", "T2", "T0"])
        #expect(model.img2PromptPresets.map(\.name) == ["V0", "V1"])

        // 向前拖动：T0 移到首位（destination = 0）
        #expect(model.movePresets(kind: .textTransform, from: IndexSet(integer: 2), to: 0))
        #expect(model.textTransformPresets.map(\.name) == ["T0", "T1", "T2"])
        #expect(model.img2PromptPresets.map(\.name) == ["V0", "V1"])

        // 写盘失败时返回 false 且显式暴露 promptErrorMessage，不改内存态
        promptStore.shouldFailSave = true
        #expect(!model.setScenarioOverride("New override", for: .refine))
        #expect(model.promptErrorMessage != nil)
        #expect(!model.promptConfiguration.isOverridden(.refine))

        #expect(!model.deletePreset(id: t0.id))
        #expect(model.promptErrorMessage != nil)
        #expect(model.textTransformPresets.count == 3)

        // 读取 promptStore 失败时不影响正常加载 profiles
        promptStore.shouldFailLoad = true
        model.load()
        #expect(model.profiles.count == 1)
    }
}

private enum TestPromptPersistenceError: Error {
    case diskFull
}

private nonisolated final class FlakyLLMProfileStore: LLMProfileStore, Sendable {
    private struct State: Sendable {
        var profiles: [LLMProfile]
        var activeID: UUID?
        var visionID: UUID?
        var failNextSave: Bool
    }

    private let state: Mutex<State>

    init(profiles: [LLMProfile], failNextSave: Bool) {
        self.state = Mutex(
            State(
                profiles: profiles,
                activeID: profiles.first?.id,
                visionID: nil,
                failNextSave: failNextSave
            )
        )
    }

    func profiles() throws -> [LLMProfile] {
        state.withLock { $0.profiles }
    }

    func saveProfiles(_ profiles: [LLMProfile]) throws {
        try state.withLock { state in
            if state.failNextSave {
                state.failNextSave = false
                throw TestPromptPersistenceError.diskFull
            }
            state.profiles = profiles
        }
    }

    func activeProfileID() -> UUID? {
        state.withLock { $0.activeID }
    }

    func setActiveProfileID(_ id: UUID?) {
        state.withLock { $0.activeID = id }
    }

    func visionProfileID() -> UUID? {
        state.withLock { $0.visionID }
    }

    func setVisionProfileID(_ id: UUID?) {
        state.withLock { $0.visionID = id }
    }
}

private nonisolated final class FailingAIPromptStore: AIPromptStore, Sendable {
    private struct State: Sendable {
        var configuration: AIPromptConfiguration
        var shouldFailLoad = false
        var shouldFailSave = false
    }

    private let state: Mutex<State>

    init(configuration: AIPromptConfiguration) {
        self.state = Mutex(State(configuration: configuration))
    }

    var shouldFailLoad: Bool {
        get { state.withLock { $0.shouldFailLoad } }
        set { state.withLock { $0.shouldFailLoad = newValue } }
    }

    var shouldFailSave: Bool {
        get { state.withLock { $0.shouldFailSave } }
        set { state.withLock { $0.shouldFailSave = newValue } }
    }

    func loadConfiguration() throws -> AIPromptConfiguration {
        try state.withLock { state in
            if state.shouldFailLoad {
                throw TestPromptPersistenceError.diskFull
            }
            return state.configuration
        }
    }

    func saveConfiguration(_ configuration: AIPromptConfiguration) throws {
        try state.withLock { state in
            if state.shouldFailSave {
                throw TestPromptPersistenceError.diskFull
            }
            state.configuration = configuration
        }
    }
}

private nonisolated final class LLMSettingsStubService: LLMService, Sendable {
    let models: [String]
    let latency: TimeInterval
    private let capturedSystemPrompt = Mutex<String?>(nil)
    private let capturedInstruction = Mutex<String?>(nil)

    init(models: [String], latency: TimeInterval) {
        self.models = models
        self.latency = latency
    }

    var lastSystemPrompt: String? {
        capturedSystemPrompt.withLock { $0 }
    }

    var lastInstruction: String? {
        capturedInstruction.withLock { $0 }
    }

    func fetchModels(profile: LLMProfile, apiKey: String) async throws(LLMError) -> [String] {
        models
    }

    func testConnection(profile: LLMProfile, apiKey: String) async throws(LLMError) -> TimeInterval {
        latency
    }

    func transformPrompt(
        _ prompt: String,
        action: LLMPromptAction,
        isNegative: Bool,
        profile: LLMProfile,
        apiKey: String
    ) async throws(LLMError) -> String {
        capturedSystemPrompt.withLock { $0 = action.defaultSystemPrompt(isNegative: isNegative) }
        return "1girl, silver hair"
    }

    func transformPrompt(
        _ prompt: String,
        systemPrompt: String,
        profile: LLMProfile,
        apiKey: String
    ) async throws(LLMError) -> String {
        capturedSystemPrompt.withLock { $0 = systemPrompt }
        return "1girl, silver hair"
    }

    func transformPromptWithCustomInstruction(
        _ prompt: String,
        instruction: String,
        isNegative: Bool,
        profile: LLMProfile,
        apiKey: String
    ) async throws(LLMError) -> String {
        capturedInstruction.withLock { $0 = instruction }
        return "1girl, rainy night"
    }

    func reversePrompt(
        from image: LLMImageInput,
        systemPrompt: String,
        profile: LLMProfile,
        apiKey: String
    ) async throws(LLMError) -> String {
        capturedSystemPrompt.withLock { $0 = systemPrompt }
        return "1girl, silver hair, serafuku"
    }

    func translateChineseToEnglish(
        _ text: String,
        profile: LLMProfile,
        apiKey: String
    ) async throws(LLMError) -> String {
        "silver hair"
    }
}
