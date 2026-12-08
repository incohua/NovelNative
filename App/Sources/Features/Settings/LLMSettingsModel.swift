import Foundation
import NovelCore
import Observation

/// 设置 -> AI 大模型与全局指令配置二级页 Model：
/// 管理 OpenAI 兼容服务端配置、钥匙串密钥、视觉反推专用模型槽位、跨模型共享指令与自定义预设，以及临时指令历史。
@MainActor
@Observable
final class LLMSettingsModel {
    private static let recentInstructionsKey = "com.incohua.novelnative.aiPrompt.recentInstructions"
    static let maxRecentInstructionsCount = 5

    private(set) var profiles: [LLMProfile] = []
    private(set) var activeProfileID: UUID?
    private(set) var visionProfileID: UUID?
    private(set) var hasConfiguredActiveLLM = false
    private(set) var promptConfiguration = AIPromptConfiguration()
    private(set) var recentCustomInstructions: [String] = []
    var activeDraft: LLMProfileDraft? {
        didSet {
            if activeDraft?.id != oldValue?.id {
                activeTestID = nil
                fetchModelsGeneration += 1
                isFetchingModels = false
                connectionTestResult = .idle
                fetchedModels = []
                errorMessage = nil
            }
        }
    }
    private(set) var connectionTestResult: ServerConnectionTestResult = .idle
    private(set) var fetchedModels: [String] = []
    private(set) var isFetchingModels = false
    private(set) var errorMessage: String?
    private(set) var promptErrorMessage: String?

    var onConfigurationChanged: (() -> Void)?

    private let credentials: any CredentialStore
    private let profileStore: any LLMProfileStore
    private let promptStore: any AIPromptStore
    private let service: any LLMService
    private let userDefaults: UserDefaults
    private var activeTestID: UUID?
    private var fetchModelsGeneration = 0

    init(
        credentials: any CredentialStore,
        profileStore: any LLMProfileStore,
        promptStore: any AIPromptStore,
        service: any LLMService,
        userDefaults: UserDefaults
    ) {
        self.credentials = credentials
        self.profileStore = profileStore
        self.promptStore = promptStore
        self.service = service
        self.userDefaults = userDefaults
    }

    var activeProfile: LLMProfile? {
        if let activeProfileID, let matched = profiles.first(where: { $0.id == activeProfileID }) {
            return matched
        }
        return profiles.first
    }

    /// 视觉反推实际生效的模型配置；未单独指定或配置已删时自动回退主力激活模型。
    var resolvedVisionProfile: LLMProfile? {
        if let visionProfileID, let matched = profiles.first(where: { $0.id == visionProfileID }) {
            return matched
        }
        return activeProfile
    }

    var textTransformPresets: [AIPromptPreset] {
        promptConfiguration.presets(for: .textTransform)
    }

    var img2PromptPresets: [AIPromptPreset] {
        promptConfiguration.presets(for: .img2Prompt)
    }

    var promptCustomizationSummary: String {
        let count = promptConfiguration.customizationCount
        if count == 0 {
            return String(localized: "默认")
        }
        return String(localized: "已自定义 \(count.formatted()) 项")
    }

    func load() {
        var loadedProfiles: [LLMProfile] = []
        var didLoadProfiles = false
        do {
            loadedProfiles = try profileStore.profiles()
            didLoadProfiles = true
        } catch {
            Log.storage.error("加载 AI 模型配置失败: \(String(describing: error))")
        }

        var loadedConfig = AIPromptConfiguration()
        var didLoadPromptConfig = false
        do {
            loadedConfig = try promptStore.loadConfiguration()
            didLoadPromptConfig = true
        } catch {
            Log.storage.error("加载全局 AI 指令配置失败: \(String(describing: error))")
        }

        if didLoadProfiles && didLoadPromptConfig {
            migrateLegacyCustomPromptsIfNeeded(profiles: &loadedProfiles, configuration: &loadedConfig)
        }

        profiles = loadedProfiles
        let storedActiveID = profileStore.activeProfileID()
        if let storedActiveID, loadedProfiles.contains(where: { $0.id == storedActiveID }) {
            activeProfileID = storedActiveID
        } else {
            activeProfileID = loadedProfiles.first?.id
        }

        let storedVisionID = profileStore.visionProfileID()
        if let storedVisionID, loadedProfiles.contains(where: { $0.id == storedVisionID }) {
            visionProfileID = storedVisionID
        } else {
            if storedVisionID != nil {
                profileStore.setVisionProfileID(nil)
            }
            visionProfileID = nil
        }

        promptConfiguration = loadedConfig
        hasConfiguredActiveLLM = activeCredentials() != nil
        loadRecentCustomInstructions()
    }

    func clearPromptError() {
        promptErrorMessage = nil
    }

    func activeCredentials() -> (profile: LLMProfile, apiKey: String)? {
        credentialsForProfile(activeProfile)
    }

    /// 解析视觉反推请求使用的配置与密钥（优先级：显式临时覆盖 > 视觉专用槽位 > 主力激活模型）。
    func activeVisionCredentials(preferredProfileID: UUID? = nil) -> (profile: LLMProfile, apiKey: String)? {
        if let preferredProfileID,
            let matched = profiles.first(where: { $0.id == preferredProfileID })
        {
            return credentialsForProfile(matched)
        }
        return credentialsForProfile(resolvedVisionProfile)
    }

    func selectProfile(_ id: UUID) {
        guard profiles.contains(where: { $0.id == id }) else { return }
        profileStore.setActiveProfileID(id)
        activeProfileID = id
        hasConfiguredActiveLLM = activeCredentials() != nil
        onConfigurationChanged?()
    }

    func selectVisionProfile(_ id: UUID?) {
        if let id, !profiles.contains(where: { $0.id == id }) {
            return
        }
        profileStore.setVisionProfileID(id)
        visionProfileID = id
        onConfigurationChanged?()
    }

    func presentAddProfile() {
        errorMessage = nil
        connectionTestResult = .idle
        fetchedModels = []
        activeDraft = .newProfile()
    }

    func presentEditor(for profile: LLMProfile) {
        errorMessage = nil
        connectionTestResult = .idle
        fetchedModels = []
        let savedKey = (try? credentials.token(for: profile.id)) ?? ""
        activeDraft = .existing(profile, apiKey: savedKey)
    }

    @discardableResult
    func saveDraft(_ draft: LLMProfileDraft) -> Bool {
        let trimmedKey = draft.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            errorMessage = APIErrorMessage.message(forLLMError: .missingAPIKey)
            return false
        }

        do {
            let validated = try LLMProfile.validated(
                id: draft.id,
                name: draft.name,
                baseURLString: draft.baseURLString,
                modelID: draft.modelID,
                temperature: draft.temperature,
                maxTokens: draft.maxTokens,
                customSystemPrompt: "",
                requireModelID: true
            )
            var list = try profileStore.profiles()
            if let index = list.firstIndex(where: { $0.id == validated.id }) {
                list[index] = validated
            } else {
                list.append(validated)
            }
            try credentials.setToken(trimmedKey, for: validated.id)
            try profileStore.saveProfiles(list)
            if draft.isNew || profileStore.activeProfileID() == nil {
                profileStore.setActiveProfileID(validated.id)
            }
            load()
            onConfigurationChanged?()
            activeDraft = nil
            errorMessage = nil
            return true
        } catch let error as LLMError {
            errorMessage = APIErrorMessage.message(forLLMError: error)
            return false
        } catch {
            Log.storage.error("保存 AI 模型配置失败: \(String(describing: error))")
            errorMessage = String(localized: "保存失败，请重试")
            return false
        }
    }

    func deleteProfile(id: UUID) {
        do {
            let remaining = try profileStore.profiles().filter { $0.id != id }
            try profileStore.saveProfiles(remaining)
            if profileStore.activeProfileID() == id {
                profileStore.setActiveProfileID(remaining.first?.id)
            }
            if profileStore.visionProfileID() == id {
                profileStore.setVisionProfileID(nil)
            }
            var keychainDeleteFailed = false
            do {
                try credentials.setToken(nil, for: id)
            } catch {
                keychainDeleteFailed = true
                Log.storage.error("删除 AI 模型钥匙串密钥失败: \(String(describing: error))")
            }
            load()
            onConfigurationChanged?()
            activeDraft = nil
            errorMessage = keychainDeleteFailed ? String(localized: "配置已移除，但清理钥匙串密钥失败") : nil
        } catch {
            Log.storage.error("删除 AI 模型配置失败: \(String(describing: error))")
            errorMessage = String(localized: "删除失败，请重试")
        }
    }

    // MARK: - 全局 AI 指令与预设管理

    func effectiveSystemPrompt(for scenario: AIPromptScenario, isNegative: Bool = false) -> String {
        promptConfiguration.effectiveSystemPrompt(for: scenario, isNegative: isNegative)
    }

    @discardableResult
    func setScenarioOverride(_ prompt: String?, for scenario: AIPromptScenario) -> Bool {
        var updated = promptConfiguration
        updated.setOverride(prompt, for: scenario)
        return persistPromptConfiguration(updated, failureMessage: String(localized: "保存失败，请重试"))
    }

    @discardableResult
    func resetScenarioOverride(for scenario: AIPromptScenario) -> Bool {
        setScenarioOverride(nil, for: scenario)
    }

    /// 新增或更新自定义预设；校验或保存失败时返回本地化提示文案，成功返回 `nil`。
    @discardableResult
    func savePreset(
        id: UUID?,
        name: String,
        kind: AIPromptPresetKind,
        systemPrompt: String
    ) -> String? {
        do {
            let validated = try AIPromptPreset.validated(
                id: id ?? UUID(),
                name: name,
                kind: kind,
                systemPrompt: systemPrompt
            )
            var updated = promptConfiguration
            if let existingIndex = updated.presets.firstIndex(where: { $0.id == validated.id }) {
                updated.presets[existingIndex] = validated
            } else {
                updated.presets.append(validated)
            }
            guard persistPromptConfiguration(updated, failureMessage: String(localized: "保存失败，请重试")) else {
                return promptErrorMessage ?? String(localized: "保存失败，请重试")
            }
            return nil
        } catch let error as LLMError {
            return APIErrorMessage.message(forLLMError: error)
        } catch {
            Log.storage.error("校验 AI 指令预设失败: \(String(describing: error))")
            return String(localized: "保存失败，请重试")
        }
    }

    @discardableResult
    func deletePreset(id: UUID) -> Bool {
        var updated = promptConfiguration
        updated.presets.removeAll { $0.id == id }
        return persistPromptConfiguration(updated, failureMessage: String(localized: "删除失败，请重试"))
    }

    /// 在指定分类分组内重排自定义预设并持久化。
    @discardableResult
    func movePresets(kind: AIPromptPresetKind, from source: IndexSet, to destination: Int) -> Bool {
        var groupItems = promptConfiguration.presets(for: kind)
        guard !groupItems.isEmpty else { return false }
        let moving = source.sorted().compactMap { index in
            groupItems.indices.contains(index) ? groupItems[index] : nil
        }
        guard !moving.isEmpty else { return false }

        var adjustedDestination = destination
        for index in source.sorted(by: >) where groupItems.indices.contains(index) {
            groupItems.remove(at: index)
            if index < adjustedDestination {
                adjustedDestination -= 1
            }
        }
        let clampedDestination = min(max(0, adjustedDestination), groupItems.count)
        groupItems.insert(contentsOf: moving, at: clampedDestination)

        var updated = promptConfiguration
        var groupIterator = groupItems.makeIterator()
        for idx in updated.presets.indices where updated.presets[idx].kind == kind {
            if let next = groupIterator.next() {
                updated.presets[idx] = next
            }
        }
        return persistPromptConfiguration(updated, failureMessage: String(localized: "保存顺序失败，请重试"))
    }

    // MARK: - 临时自定义指令历史

    func recordRecentCustomInstruction(_ instruction: String) {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var updated = recentCustomInstructions.filter { $0 != trimmed }
        updated.insert(trimmed, at: 0)
        if updated.count > Self.maxRecentInstructionsCount {
            updated = Array(updated.prefix(Self.maxRecentInstructionsCount))
        }
        recentCustomInstructions = updated
        userDefaults.set(updated, forKey: Self.recentInstructionsKey)
    }

    func clearRecentCustomInstructions() {
        recentCustomInstructions = []
        userDefaults.removeObject(forKey: Self.recentInstructionsKey)
    }

    // MARK: - 模型拉取、连接测试与提示词执行

    @discardableResult
    func fetchModels(for draft: LLMProfileDraft) async -> Bool {
        let trimmedKey = draft.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            errorMessage = APIErrorMessage.message(forLLMError: .missingAPIKey)
            return false
        }

        let probeProfile: LLMProfile
        do {
            probeProfile = try LLMProfile.validated(
                id: draft.id,
                name: draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Probe" : draft.name,
                baseURLString: draft.baseURLString,
                modelID: draft.modelID,
                requireModelID: false
            )
        } catch {
            errorMessage = APIErrorMessage.message(forLLMError: error)
            return false
        }

        fetchModelsGeneration += 1
        let generation = fetchModelsGeneration
        isFetchingModels = true
        errorMessage = nil
        defer {
            if fetchModelsGeneration == generation {
                isFetchingModels = false
            }
        }

        do {
            let models = try await service.fetchModels(profile: probeProfile, apiKey: trimmedKey)
            guard fetchModelsGeneration == generation else { return false }
            fetchedModels = models
            if models.isEmpty {
                errorMessage = String(localized: "远端未返回可用模型，可手动填写模型 ID")
                return false
            }
            return true
        } catch {
            guard fetchModelsGeneration == generation else { return false }
            errorMessage = APIErrorMessage.message(forLLMError: error)
            return false
        }
    }

    func testConnection(for draft: LLMProfileDraft) async {
        let trimmedKey = draft.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            connectionTestResult = .failed(message: APIErrorMessage.message(forLLMError: .missingAPIKey))
            return
        }

        let probeProfile: LLMProfile
        do {
            probeProfile = try LLMProfile.validated(
                id: draft.id,
                name: draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Probe" : draft.name,
                baseURLString: draft.baseURLString,
                modelID: draft.modelID,
                requireModelID: false
            )
        } catch {
            connectionTestResult = .failed(message: APIErrorMessage.message(forLLMError: error))
            return
        }

        let testID = UUID()
        activeTestID = testID
        connectionTestResult = .testing

        do {
            let seconds = try await service.testConnection(profile: probeProfile, apiKey: trimmedKey)
            guard activeTestID == testID else { return }
            let ms = max(1, Int((seconds * 1_000).rounded()))
            connectionTestResult = .succeeded(milliseconds: ms)
        } catch {
            guard activeTestID == testID else { return }
            connectionTestResult = .failed(message: APIErrorMessage.message(forLLMError: error))
        }
    }

    func transformPrompt(
        _ prompt: String,
        action: LLMPromptAction,
        isNegative: Bool
    ) async throws(LLMError) -> String {
        try await transformPrompt(prompt, request: .builtIn(action), isNegative: isNegative)
    }

    func transformPrompt(
        _ prompt: String,
        request: AIPromptExecutionRequest,
        isNegative: Bool
    ) async throws(LLMError) -> String {
        guard let active = activeCredentials() else {
            throw .missingAPIKey
        }
        switch request {
        case .builtIn(let action):
            let resolvedSystem = promptConfiguration.effectiveSystemPrompt(
                for: action.scenario,
                isNegative: isNegative
            )
            return try await service.transformPrompt(
                prompt,
                systemPrompt: resolvedSystem,
                profile: active.profile,
                apiKey: active.apiKey
            )
        case .preset(let preset):
            return try await service.transformPrompt(
                prompt,
                systemPrompt: preset.systemPrompt,
                profile: active.profile,
                apiKey: active.apiKey
            )
        case .customInstruction(let instruction):
            return try await service.transformPromptWithCustomInstruction(
                prompt,
                instruction: instruction,
                isNegative: isNegative,
                profile: active.profile,
                apiKey: active.apiKey
            )
        }
    }

    func reversePrompt(
        from image: LLMImageInput,
        preferredProfileID: UUID? = nil,
        systemPrompt: String
    ) async throws(LLMError) -> String {
        guard let credentials = activeVisionCredentials(preferredProfileID: preferredProfileID) else {
            throw .missingAPIKey
        }
        return try await service.reversePrompt(
            from: image,
            systemPrompt: systemPrompt,
            profile: credentials.profile,
            apiKey: credentials.apiKey
        )
    }

    // MARK: - Private

    private func credentialsForProfile(_ profile: LLMProfile?) -> (profile: LLMProfile, apiKey: String)? {
        guard let profile,
            !profile.modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let key = try? credentials.token(for: profile.id)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !key.isEmpty
        else {
            return nil
        }
        return (profile, key)
    }

    /// 两阶段幂等迁移旧版挂在单个 `LLMProfile` 下的非空 `customSystemPrompt` 为全局文本预设：
    /// 仅在预设落盘与旧字段清理均成功后才置位 `hasMigratedLegacyProfilePrompts = true`，任一步失败下次启动可幂等重试。
    private func migrateLegacyCustomPromptsIfNeeded(
        profiles: inout [LLMProfile],
        configuration: inout AIPromptConfiguration
    ) {
        guard !configuration.hasMigratedLegacyProfilePrompts else { return }

        var migratedProfiles = profiles
        var migratedConfig = configuration
        var existingTextPrompts = Set(
            migratedConfig.presets(for: .textTransform)
                .map { $0.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines) }
        )
        var existingNames = Set(migratedConfig.presets.map(\.name))
        var didAppendPreset = false
        var didMutateProfiles = false

        for index in migratedProfiles.indices {
            let legacy = migratedProfiles[index].customSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
            if !legacy.isEmpty {
                if existingTextPrompts.insert(legacy).inserted {
                    let displayName = migratedProfiles[index].name.trimmingCharacters(in: .whitespacesAndNewlines)
                    let baseName =
                        displayName.isEmpty
                        ? String(localized: "旧版系统指令")
                        : String(localized: "\(displayName) 系统指令")
                    let uniqueName = Self.makeUniquePresetName(base: baseName, existingNames: &existingNames)
                    migratedConfig.presets.append(
                        AIPromptPreset(
                            name: uniqueName,
                            kind: .textTransform,
                            systemPrompt: legacy
                        )
                    )
                    didAppendPreset = true
                }
                migratedProfiles[index].customSystemPrompt = ""
                didMutateProfiles = true
            }
        }

        do {
            if didAppendPreset {
                // 阶段 1：先安全落盘迁移出的预设，暂不置位完成标记，防清理旧配置失败造成永久残留
                try promptStore.saveConfiguration(migratedConfig)
                configuration = migratedConfig
            }
            if didMutateProfiles {
                // 阶段 2：清理旧版 profile.customSystemPrompt
                try profileStore.saveProfiles(migratedProfiles)
                profiles = migratedProfiles
            }
            // 阶段 3：前两步均成功后才置位一次性迁移标记
            migratedConfig.hasMigratedLegacyProfilePrompts = true
            try promptStore.saveConfiguration(migratedConfig)
            configuration = migratedConfig
        } catch {
            Log.storage.error("迁移旧版 AI 系统指令失败，将在下次加载时重试: \(String(describing: error))")
        }
    }

    private static func makeUniquePresetName(base: String, existingNames: inout Set<String>) -> String {
        if existingNames.insert(base).inserted {
            return base
        }
        var suffix = 2
        while true {
            let candidate = "\(base) \(suffix)"
            if existingNames.insert(candidate).inserted {
                return candidate
            }
            suffix += 1
        }
    }

    @discardableResult
    private func persistPromptConfiguration(
        _ configuration: AIPromptConfiguration,
        failureMessage: String
    ) -> Bool {
        do {
            try promptStore.saveConfiguration(configuration)
            promptConfiguration = configuration
            promptErrorMessage = nil
            onConfigurationChanged?()
            return true
        } catch {
            Log.storage.error("保存全局 AI 指令配置失败: \(String(describing: error))")
            promptErrorMessage = failureMessage
            return false
        }
    }

    private func loadRecentCustomInstructions() {
        let saved = userDefaults.stringArray(forKey: Self.recentInstructionsKey) ?? []
        recentCustomInstructions = Array(
            saved
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .prefix(Self.maxRecentInstructionsCount)
        )
    }
}

#if DEBUG
    extension LLMSettingsModel {
        static func preview(
            dependencies: AppDependencies = .preview(),
            userDefaults: UserDefaults? = nil
        ) -> LLMSettingsModel {
            let resolvedDefaults =
                userDefaults
                ?? UserDefaults(suiteName: "com.incohua.novelnative.preview.llm.\(UUID().uuidString)")
                ?? .standard
            return LLMSettingsModel(
                credentials: dependencies.credentials,
                profileStore: dependencies.llmProfiles,
                promptStore: dependencies.aiPromptStore,
                service: dependencies.llmService,
                userDefaults: resolvedDefaults
            )
        }
    }
#endif
