import Foundation
import NovelCore
import SwiftData
import Translation

@testable import NovelNative

/// 单元测试专用构造工厂：统一注入隔离的内存桩与独立 `UserDefaults`，严禁触碰宿主机 `.standard` 或真实钥匙串。
@MainActor
enum TestModelFactory {
    static func makeTestUserDefaults() -> UserDefaults {
        let suiteName = "com.incohua.novelnative.tests.\(UUID().uuidString)"
        return UserDefaults(suiteName: suiteName) ?? .standard
    }

    static func makePendingRecoveryStore() -> PendingGenerationRecoveryStore {
        let directory = FileManager.default.temporaryDirectory.appending(
            path: "NovelNativeTestsPending-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        return PendingGenerationRecoveryStore(directoryURL: directory)
    }

    static func makeCatalogPacksSettingsModel(
        fullCatalogPack: any SQLiteDataPackManaging = InMemorySQLiteDataPackManager(
            archiveSizeBytes: SQLiteDataPackManifest.fullTagCatalog.fileSize
        ),
        zhDictionaryPack: any SQLiteDataPackManaging = InMemorySQLiteDataPackManager(
            archiveSizeBytes: SQLiteDataPackManifest.zhDictionary.fileSize
        ),
        cooccurrencePack: any CooccurrenceDataPackManaging = InMemoryCooccurrenceDataPackManager(),
        userDefaults: UserDefaults? = nil
    ) -> CatalogPacksSettingsModel {
        CatalogPacksSettingsModel(
            fullCatalogPack: fullCatalogPack,
            zhDictionaryPack: zhDictionaryPack,
            cooccurrencePack: cooccurrencePack,
            userDefaults: userDefaults ?? makeTestUserDefaults()
        )
    }

    static func makeLLMSettingsModel(
        credentials: any CredentialStore = InMemoryCredentialStore(),
        profileStore: any LLMProfileStore = InMemoryLLMProfileStore(),
        promptStore: any AIPromptStore = InMemoryAIPromptStore(),
        service: any LLMService = OpenAILLMClient(),
        userDefaults: UserDefaults? = nil
    ) -> LLMSettingsModel {
        LLMSettingsModel(
            credentials: credentials,
            profileStore: profileStore,
            promptStore: promptStore,
            service: service,
            userDefaults: userDefaults ?? makeTestUserDefaults()
        )
    }

    static func makeTranslationSettingsModel(
        credentials: any CredentialStore = InMemoryCredentialStore(),
        settingsStore: any TranslationSettingsStore = InMemoryTranslationSettingsStore(),
        coordinator: PromptTranslationCoordinator? = nil,
        applePackStatusProvider: @escaping @Sendable () async -> LanguageAvailability.Status = {
            await AppleNativePromptTranslator.languagePackStatus()
        }
    ) -> TranslationSettingsModel {
        let resolvedCoordinator =
            coordinator
            ?? PromptTranslationCoordinator(
                settingsStore: settingsStore,
                engines: []
            )
        return TranslationSettingsModel(
            credentials: credentials,
            settingsStore: settingsStore,
            coordinator: resolvedCoordinator,
            applePackStatusProvider: applePackStatusProvider
        )
    }

    static func makeSettingsModel(
        credentials: any CredentialStore = InMemoryCredentialStore(),
        servers: any ServerProfileStore = InMemoryServerProfileStore(),
        http: any HTTPClient = OfflineHTTPClient(),
        imageFiles: any GalleryImageFileStore = InMemoryImageFileStore(),
        fullCatalogPack: any SQLiteDataPackManaging = InMemorySQLiteDataPackManager(
            archiveSizeBytes: SQLiteDataPackManifest.fullTagCatalog.fileSize
        ),
        zhDictionaryPack: any SQLiteDataPackManaging = InMemorySQLiteDataPackManager(
            archiveSizeBytes: SQLiteDataPackManifest.zhDictionary.fileSize
        ),
        cooccurrencePack: any CooccurrenceDataPackManaging = InMemoryCooccurrenceDataPackManager(),
        llmProfileStore: any LLMProfileStore = InMemoryLLMProfileStore(),
        aiPromptStore: any AIPromptStore = InMemoryAIPromptStore(),
        llmService: any LLMService = OpenAILLMClient(),
        translationSettingsStore: any TranslationSettingsStore = InMemoryTranslationSettingsStore(),
        translationCoordinator: PromptTranslationCoordinator? = nil,
        applePackStatusProvider: @escaping @Sendable () async -> LanguageAvailability.Status = {
            await AppleNativePromptTranslator.languagePackStatus()
        },
        localUpscalerModels: any LocalUpscalerModelManaging = InMemoryLocalUpscalerModelStore(),
        userDefaults: UserDefaults? = nil
    ) -> SettingsModel {
        let resolvedDefaults = userDefaults ?? makeTestUserDefaults()
        let catalogPacks = makeCatalogPacksSettingsModel(
            fullCatalogPack: fullCatalogPack,
            zhDictionaryPack: zhDictionaryPack,
            cooccurrencePack: cooccurrencePack,
            userDefaults: resolvedDefaults
        )
        let llm = makeLLMSettingsModel(
            credentials: credentials,
            profileStore: llmProfileStore,
            promptStore: aiPromptStore,
            service: llmService,
            userDefaults: resolvedDefaults
        )
        let translation = makeTranslationSettingsModel(
            credentials: credentials,
            settingsStore: translationSettingsStore,
            coordinator: translationCoordinator,
            applePackStatusProvider: applePackStatusProvider
        )
        let localUpscaleModels = LocalUpscaleModelsSettingsModel(
            modelStore: localUpscalerModels
        )
        return SettingsModel(
            credentials: credentials,
            servers: servers,
            http: http,
            imageFiles: imageFiles,
            catalogPacks: catalogPacks,
            llm: llm,
            translation: translation,
            localUpscaleModels: localUpscaleModels,
            userDefaults: resolvedDefaults
        )
    }

    static func makeGenerateModel(
        settings: SettingsModel? = nil,
        imageFiles: any GalleryImageFileStore = InMemoryImageFileStore(),
        recipeImageFiles: any GalleryImageFileStore = InMemoryImageFileStore(),
        stylePresetStore: StylePresetStore = .inMemory(),
        parameterStore: GenerationParameterStore = .inMemory(),
        tagCatalog: any TagCatalogQuerying = InMemoryTagCatalogRepository.previewSample(),
        cooccurrencePack: any CooccurrenceDataPackManaging = InMemoryCooccurrenceDataPackManager(),
        danbooruOnline: (any DanbooruOnlineTagQuerying)? = nil,
        translationCoordinator: PromptTranslationCoordinator? = nil,
        backgroundGuard: BackgroundExecutionGuard = .noop(),
        recoveryStore: PendingGenerationRecoveryStore? = nil,
        parameterPersistDebounce: Duration = .zero
    ) -> GenerateModel {
        let resolvedSettings = settings ?? makeSettingsModel()
        let resolvedCoordinator = translationCoordinator ?? resolvedSettings.translation.coordinator
        return GenerateModel(
            settings: resolvedSettings,
            imageFiles: imageFiles,
            recipeImageFiles: recipeImageFiles,
            stylePresetStore: stylePresetStore,
            parameterStore: parameterStore,
            tagCatalog: tagCatalog,
            cooccurrencePack: cooccurrencePack,
            danbooruOnline: danbooruOnline,
            translationCoordinator: resolvedCoordinator,
            backgroundGuard: backgroundGuard,
            recoveryStore: recoveryStore ?? makePendingRecoveryStore(),
            parameterPersistDebounce: parameterPersistDebounce
        )
    }

    static func makeGalleryModel(
        modelContainer: ModelContainer = AppDependencies.makeModelContainer(inMemory: true),
        imageFiles: any GalleryImageFileStore = InMemoryImageFileStore(),
        tagCatalog: any TagCatalogQuerying = InMemoryTagCatalogRepository.previewSample(),
        userDefaults: UserDefaults? = nil
    ) -> GalleryModel {
        GalleryModel(
            modelContainer: modelContainer,
            imageFiles: imageFiles,
            tagCatalog: tagCatalog,
            userDefaults: userDefaults
        )
    }

    static func makeAppModel(
        dependencies: AppDependencies = .preview(),
        userDefaults: UserDefaults? = nil,
        recoveryStore: PendingGenerationRecoveryStore? = nil
    ) -> AppModel {
        AppModel(
            dependencies: dependencies,
            userDefaults: userDefaults ?? makeTestUserDefaults(),
            recoveryStore: recoveryStore ?? makePendingRecoveryStore()
        )
    }
}
