import Foundation
import NovelCore
import SwiftData
import Synchronization

/// App 用到的全部外部服务。只在组合根（`AppModel`）里使用，不放进 SwiftUI Environment。
struct AppDependencies: Sendable {
    var isLive: Bool
    var credentials: any CredentialStore
    var servers: any ServerProfileStore
    var http: any HTTPClient
    var imageFiles: any GalleryImageFileStore
    var recipeImageFiles: any GalleryImageFileStore
    var tagCatalog: any TagCatalogQuerying
    var fullCatalogPack: any SQLiteDataPackManaging
    var zhDictionaryPack: any SQLiteDataPackManaging
    var cooccurrencePack: any CooccurrenceDataPackManaging
    var danbooruOnline: (any DanbooruOnlineTagQuerying)?
    var llmProfiles: any LLMProfileStore
    var aiPromptStore: any AIPromptStore
    var llmService: any LLMService
    var translationSettings: any TranslationSettingsStore
    var translationCoordinator: PromptTranslationCoordinator
    var localUpscalerModels: any LocalUpscalerModelManaging
    var localUpscalerEngine: any LocalUpscalerExecuting
    var modelContainer: ModelContainer

    static func makeModelContainer(inMemory: Bool) -> ModelContainer {
        if !inMemory {
            try? FileManager.default.createDirectory(
                at: URL.applicationSupportDirectory,
                withIntermediateDirectories: true
            )
        }
        let schema = Schema([GalleryRecord.self])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory)
        do {
            return try ModelContainer(for: schema, configurations: [configuration])
        } catch {
            Log.storage.error("创建 SwiftData ModelContainer 失败，降级为内存容器: \(String(describing: error))")
            let fallback = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
            do {
                return try ModelContainer(for: schema, configurations: [fallback])
            } catch {
                fatalError("无法初始化内存 ModelContainer: \(error)")
            }
        }
    }

    static func makeLiveTagCatalog() -> any TagCatalogQuerying {
        let dbURL = Bundle.main.url(forResource: "danbooru_tags", withExtension: "sqlite")
        return LazyTagCatalogRepository(databaseURL: dbURL) {
            InMemoryTagCatalogRepository.previewSample()
        }
    }

    static func live() -> AppDependencies {
        let http = URLSessionHTTPClient()
        let bundledCatalog = makeLiveTagCatalog()
        let fullCatalogBox = HotSwappableSQLiteRepository<GRDBTagCatalogRepository> { url in
            try GRDBTagCatalogRepository(databaseURL: url)
        }
        let zhDictionaryBox = HotSwappableSQLiteRepository<GRDBZhDictionaryRepository> { url in
            try GRDBZhDictionaryRepository(databaseURL: url)
        }
        let mergedCacheInvalidator = Mutex<(@Sendable () -> Void)?>(nil)
        let invalidateMergedCache: @Sendable () -> Void = {
            mergedCacheInvalidator.withLock { $0 }?()
        }
        let fullCatalogPack = SQLiteDataPackManager(
            manifest: .fullTagCatalog,
            http: http,
            onBeforeReplaceOrRemove: {
                await fullCatalogBox.invalidate()
                invalidateMergedCache()
            },
            onDidChangeDatabase: { _ in
                invalidateMergedCache()
            }
        )
        let zhDictionaryPack = SQLiteDataPackManager(
            manifest: .zhDictionary,
            http: http,
            onBeforeReplaceOrRemove: {
                await zhDictionaryBox.invalidate()
                invalidateMergedCache()
            },
            onDidChangeDatabase: { _ in
                invalidateMergedCache()
            }
        )
        let compositeCatalog = CompositeTagCatalogRepository(
            bundledCatalog: bundledCatalog,
            fullCatalogProvider: {
                await fullCatalogBox.repository(from: fullCatalogPack)
            },
            zhDictionaryProvider: {
                await zhDictionaryBox.repository(from: zhDictionaryPack)
            }
        )
        mergedCacheInvalidator.withLock { $0 = { compositeCatalog.invalidateCache() } }

        let credentials = KeychainCredentialStore()
        let llmProfiles = UserDefaultsLLMProfileStore()
        let aiPromptStore = UserDefaultsAIPromptStore()
        let llmService = OpenAILLMClient()
        let translationSettings = UserDefaultsTranslationSettingsStore()
        let fastTranslationHTTP = makeFastTranslationHTTPClient()
        let translationCoordinator = PromptTranslationCoordinator(
            settingsStore: translationSettings,
            engines: [
                AppleNativePromptTranslator(),
                BingPromptTranslator(http: fastTranslationHTTP),
                BaiduPromptTranslator(
                    http: fastTranslationHTTP,
                    settingsStore: translationSettings,
                    credentials: credentials
                ),
                GooglePromptTranslator(http: fastTranslationHTTP),
                LLMPromptTranslator(
                    llmService: llmService,
                    profileStore: llmProfiles,
                    credentials: credentials
                ),
            ]
        )

        let compiledUpscalerDir = URL.applicationSupportDirectory.appending(
            path: "NovelNative/UpscaleModels/compiled",
            directoryHint: .isDirectory
        )
        let localUpscalerModels = LocalUpscalerModelStore(
            http: http,
            onModelRemovedOrReplaced: { id in
                let compiledURL = compiledUpscalerDir.appending(
                    path: "\(id.rawValue).mlmodelc",
                    directoryHint: .isDirectory
                )
                try? FileManager.default.removeItem(at: compiledURL)
            }
        )
        let localUpscalerEngine = LocalUpscalerEngine(
            modelStore: localUpscalerModels,
            compiledDirectoryURL: compiledUpscalerDir
        )

        return AppDependencies(
            isLive: true,
            credentials: credentials,
            servers: UserDefaultsServerProfileStore(),
            http: http,
            imageFiles: ApplicationSupportImageFileStore(),
            recipeImageFiles: ApplicationSupportImageFileStore(
                directoryURL: URL.applicationSupportDirectory.appending(
                    path: "RecipeImages",
                    directoryHint: .isDirectory
                )
            ),
            tagCatalog: compositeCatalog,
            fullCatalogPack: fullCatalogPack,
            zhDictionaryPack: zhDictionaryPack,
            cooccurrencePack: CooccurrenceDataPackManager(http: http),
            danbooruOnline: DanbooruOnlineTagSource(http: http),
            llmProfiles: llmProfiles,
            aiPromptStore: aiPromptStore,
            llmService: llmService,
            translationSettings: translationSettings,
            translationCoordinator: translationCoordinator,
            localUpscalerModels: localUpscalerModels,
            localUpscalerEngine: localUpscalerEngine,
            modelContainer: makeModelContainer(inMemory: false)
        )
    }

    private static func makeFastTranslationHTTPClient() -> URLSessionHTTPClient {
        URLSessionHTTPClient(
            session: URLSessionHTTPClient.makeHardenedSession(
                timeoutIntervalForRequest: 6,
                timeoutIntervalForResource: 10
            )
        )
    }

    #if DEBUG
        /// 预览和测试用：不碰钥匙串、真实网络和生产磁盘目录。
        static func preview(
            credentials: any CredentialStore = InMemoryCredentialStore(),
            servers: any ServerProfileStore = InMemoryServerProfileStore(),
            http: any HTTPClient = OfflineHTTPClient(),
            imageFiles: any GalleryImageFileStore = InMemoryImageFileStore(),
            recipeImageFiles: any GalleryImageFileStore = InMemoryImageFileStore(),
            tagCatalog: any TagCatalogQuerying = InMemoryTagCatalogRepository.previewSample(),
            fullCatalogPack: any SQLiteDataPackManaging = InMemorySQLiteDataPackManager(
                archiveSizeBytes: SQLiteDataPackManifest.fullTagCatalog.fileSize
            ),
            zhDictionaryPack: any SQLiteDataPackManaging = InMemorySQLiteDataPackManager(
                archiveSizeBytes: SQLiteDataPackManifest.zhDictionary.fileSize
            ),
            cooccurrencePack: any CooccurrenceDataPackManaging = InMemoryCooccurrenceDataPackManager(
                initiallyInstalled: true
            ),
            danbooruOnline: (any DanbooruOnlineTagQuerying)? = nil,
            llmProfiles: any LLMProfileStore = InMemoryLLMProfileStore(),
            aiPromptStore: any AIPromptStore = InMemoryAIPromptStore(),
            llmService: any LLMService = OpenAILLMClient(),
            translationSettings: any TranslationSettingsStore = InMemoryTranslationSettingsStore(),
            translationCoordinator: PromptTranslationCoordinator? = nil,
            localUpscalerModels: any LocalUpscalerModelManaging = InMemoryLocalUpscalerModelStore(),
            localUpscalerEngine: any LocalUpscalerExecuting = PreviewLocalUpscalerEngine(),
            modelContainer: ModelContainer = makeModelContainer(inMemory: true)
        ) -> AppDependencies {
            let resolvedCoordinator =
                translationCoordinator
                ?? PromptTranslationCoordinator(
                    settingsStore: translationSettings,
                    engines: []
                )
            return AppDependencies(
                isLive: false,
                credentials: credentials,
                servers: servers,
                http: http,
                imageFiles: imageFiles,
                recipeImageFiles: recipeImageFiles,
                tagCatalog: tagCatalog,
                fullCatalogPack: fullCatalogPack,
                zhDictionaryPack: zhDictionaryPack,
                cooccurrencePack: cooccurrencePack,
                danbooruOnline: danbooruOnline,
                llmProfiles: llmProfiles,
                aiPromptStore: aiPromptStore,
                llmService: llmService,
                translationSettings: translationSettings,
                translationCoordinator: resolvedCoordinator,
                localUpscalerModels: localUpscalerModels,
                localUpscalerEngine: localUpscalerEngine,
                modelContainer: modelContainer
            )
        }
    #endif
}
