import Foundation
import NovelCore
import Observation
import Translation

/// 设置 -> 翻译引擎二级页 Model：管理自动/手动策略、百度翻译凭证、Apple 离线语言包状态与连通性测速。
@MainActor
@Observable
final class TranslationSettingsModel {
    var selectionMode: TranslationSelectionMode = .automatic {
        didSet {
            guard !isLoadingPreferences, selectionMode != oldValue else { return }
            persistSettings()
        }
    }

    var preferredEngine: TranslationEngineKind = .apple {
        didSet {
            guard !isLoadingPreferences, preferredEngine != oldValue else { return }
            persistSettings()
        }
    }

    var autoFallback = true {
        didSet {
            guard !isLoadingPreferences, autoFallback != oldValue else { return }
            persistSettings()
        }
    }

    var baiduAppID = ""
    var baiduSecretKey = ""
    private(set) var testResult: TranslationTestResult = .idle
    private(set) var errorMessage: String?
    private(set) var applePackStatus: LanguageAvailability.Status?
    private(set) var isPreparingApplePack = false
    private(set) var applePackDownloadConfiguration: TranslationSession.Configuration?

    let coordinator: PromptTranslationCoordinator

    private let credentials: any CredentialStore
    private let settingsStore: any TranslationSettingsStore
    private let applePackStatusProvider: @Sendable () async -> LanguageAvailability.Status
    private var isLoadingPreferences = false
    private var applePackRequestGeneration = 0
    private var translationTestGeneration = 0

    init(
        credentials: any CredentialStore,
        settingsStore: any TranslationSettingsStore,
        coordinator: PromptTranslationCoordinator,
        applePackStatusProvider: @escaping @Sendable () async -> LanguageAvailability.Status = {
            await AppleNativePromptTranslator.languagePackStatus()
        }
    ) {
        self.credentials = credentials
        self.settingsStore = settingsStore
        self.coordinator = coordinator
        self.applePackStatusProvider = applePackStatusProvider
    }

    var strategySummary: String {
        switch selectionMode {
        case .automatic:
            String(localized: "自动")
        case .manual:
            TranslationEngineLabels.title(for: preferredEngine)
        }
    }

    var showsApplePackRow: Bool {
        selectionMode == .automatic || preferredEngine == .apple
    }

    func load() {
        isLoadingPreferences = true
        let saved = settingsStore.loadSettings()
        selectionMode = saved.selectionMode
        preferredEngine = saved.preferredEngine
        autoFallback = saved.autoFallback
        baiduAppID = saved.baiduAppID
        baiduSecretKey = (try? credentials.token(for: TranslationCredential.baiduSecretID)) ?? ""
        isLoadingPreferences = false
    }

    func selectAutomatic() {
        guard selectionMode != .automatic else { return }
        translationTestGeneration += 1
        isLoadingPreferences = true
        selectionMode = .automatic
        isLoadingPreferences = false
        testResult = .idle
        persistSettings()
    }

    func selectManualEngine(_ engine: TranslationEngineKind) {
        guard selectionMode != .manual || preferredEngine != engine else { return }
        translationTestGeneration += 1
        isLoadingPreferences = true
        selectionMode = .manual
        preferredEngine = engine
        isLoadingPreferences = false
        testResult = .idle
        persistSettings()
    }

    func saveBaiduCredentials() {
        let trimmedAppID = baiduAppID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSecret = baiduSecretKey.trimmingCharacters(in: .whitespacesAndNewlines)
        baiduAppID = trimmedAppID
        baiduSecretKey = trimmedSecret

        do {
            try credentials.setToken(
                trimmedSecret.isEmpty ? nil : trimmedSecret,
                for: TranslationCredential.baiduSecretID
            )
            persistSettings()
            errorMessage = nil
        } catch {
            Log.storage.error("保存百度翻译密钥失败: \(String(describing: error))")
            errorMessage = String(localized: "保存百度翻译密钥失败")
        }
    }

    func testTranslation(sampleText: String) async {
        let trimmedSample = sampleText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSample.isEmpty else {
            testResult = .failed(message: APIErrorMessage.message(forTranslationError: .emptyText))
            return
        }
        if selectionMode == .manual && preferredEngine == .baidu {
            saveBaiduCredentials()
        }

        translationTestGeneration += 1
        let generation = translationTestGeneration
        testResult = .testing
        do {
            let output: (result: PromptTranslationResult, elapsedMilliseconds: Int)
            switch selectionMode {
            case .automatic:
                output = try await coordinator.testAutomaticChain(sampleText: trimmedSample)
            case .manual:
                output = try await coordinator.testEngine(
                    preferredEngine,
                    sampleText: trimmedSample
                )
            }
            guard translationTestGeneration == generation else { return }
            testResult = .succeeded(
                englishText: output.result.englishText,
                engine: output.result.engine,
                milliseconds: output.elapsedMilliseconds
            )
        } catch {
            guard translationTestGeneration == generation else { return }
            testResult = .failed(message: APIErrorMessage.message(forTranslationError: error))
        }
    }

    func refreshApplePackStatus() async {
        applePackStatus = await applePackStatusProvider()
    }

    /// 触发系统离线语言包准备流程；挂载在根视图 `RootView` 的 `.translationTask` 上，离开设置子页不会中断下载。
    func requestApplePackDownload() {
        guard applePackStatus != .installed, applePackStatus != .unsupported else { return }
        applePackRequestGeneration += 1
        isPreparingApplePack = true
        if var existing = applePackDownloadConfiguration {
            existing.invalidate()
            applePackDownloadConfiguration = existing
        } else {
            applePackDownloadConfiguration = TranslationSession.Configuration(
                source: AppleNativePromptTranslator.sourceLanguage,
                target: AppleNativePromptTranslator.targetLanguage
            )
        }
    }

    func beginApplePackPreparation() -> Int {
        isPreparingApplePack = true
        return applePackRequestGeneration
    }

    func finishApplePackPreparation(generation: Int) async {
        defer {
            if applePackRequestGeneration == generation {
                isPreparingApplePack = false
                applePackDownloadConfiguration = nil
            }
        }
        let updatedStatus = await applePackStatusProvider()
        if applePackRequestGeneration == generation {
            applePackStatus = updatedStatus
        }
    }

    func clearCache() {
        let coordinator = coordinator
        Task {
            await coordinator.clearCache()
        }
    }

    private func persistSettings() {
        let updated = TranslationSettings(
            selectionMode: selectionMode,
            preferredEngine: preferredEngine,
            autoFallback: autoFallback,
            baiduAppID: baiduAppID.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        do {
            try settingsStore.saveSettings(updated)
            errorMessage = nil
        } catch {
            Log.storage.error("保存翻译引擎配置失败: \(String(describing: error))")
            errorMessage = String(localized: "保存翻译设置失败")
        }
        clearCache()
    }
}

#if DEBUG
    extension TranslationSettingsModel {
        static func preview(dependencies: AppDependencies = .preview()) -> TranslationSettingsModel {
            TranslationSettingsModel(
                credentials: dependencies.credentials,
                settingsStore: dependencies.translationSettings,
                coordinator: dependencies.translationCoordinator
            )
        }
    }
#endif
