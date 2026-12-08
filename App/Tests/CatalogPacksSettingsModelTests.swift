import Foundation
import NovelCore
import Testing

@testable import NovelNative

@MainActor
struct CatalogPacksSettingsModelTests {
    @Test("按需下载、状态查询与卸载共现预测词包状态流转正常")
    func cooccurrencePackDownloadAndRemoveLifecycle() async throws {
        let pack = InMemoryCooccurrenceDataPackManager(initiallyInstalled: false)
        let model = TestModelFactory.makeCatalogPacksSettingsModel(cooccurrencePack: pack)
        await model.refreshCooccurrenceStatus()
        #expect(model.cooccurrencePackStatus == .notInstalled)

        model.downloadCooccurrencePack()
        for _ in 0..<40 {
            if model.cooccurrencePackStatus.isInstalled { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.cooccurrencePackStatus.isInstalled)

        await model.removeCooccurrencePack()
        #expect(model.cooccurrencePackStatus == .notInstalled)
    }

    @Test("完整词库与中文词典包下载卸载以及 Danbooru 在线补全开关持久化正常")
    func fullCatalogZhDictionaryAndDanbooruToggleLifecycle() async throws {
        let suiteName = "SettingsCatalogPackTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let fullPack = InMemorySQLiteDataPackManager(
            archiveSizeBytes: SQLiteDataPackManifest.fullTagCatalog.fileSize,
            initiallyInstalled: false
        )
        let zhPack = InMemorySQLiteDataPackManager(
            archiveSizeBytes: SQLiteDataPackManifest.zhDictionary.fileSize,
            initiallyInstalled: false
        )
        let model = TestModelFactory.makeCatalogPacksSettingsModel(
            fullCatalogPack: fullPack,
            zhDictionaryPack: zhPack,
            userDefaults: defaults
        )
        model.load()
        await model.refreshStatuses()

        #expect(model.danbooruAutocompleteEnabled)
        model.danbooruAutocompleteEnabled = false

        let reloaded = TestModelFactory.makeCatalogPacksSettingsModel(userDefaults: defaults)
        reloaded.load()
        #expect(!reloaded.danbooruAutocompleteEnabled)

        model.downloadFullCatalogPack()
        model.downloadZhDictionaryPack()
        for _ in 0..<40 {
            if model.fullCatalogPackStatus.isInstalled && model.zhDictionaryPackStatus.isInstalled { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.fullCatalogPackStatus.isInstalled)
        #expect(model.zhDictionaryPackStatus.isInstalled)

        await model.removeFullCatalogPack()
        await model.removeZhDictionaryPack()
        #expect(model.fullCatalogPackStatus == .notInstalled)
        #expect(model.zhDictionaryPackStatus == .notInstalled)
    }

    @Test("数据包下载失败时由 App 层将类型化错误映射为用户可读中文文案，取消不展示错误，并同步回传设置主页")
    func dataPackErrorMappingInAppLayer() async throws {
        let failingCatalogPack = InMemorySQLiteDataPackManager(
            archiveSizeBytes: SQLiteDataPackManifest.fullTagCatalog.fileSize,
            initiallyInstalled: false,
            simulatedError: .checksumMismatch
        )
        let failingCooccurrencePack = InMemoryCooccurrenceDataPackManager(
            initiallyInstalled: false,
            simulatedFailure: .httpFailed(503)
        )
        let cancelledZhPack = InMemorySQLiteDataPackManager(
            archiveSizeBytes: SQLiteDataPackManifest.zhDictionary.fileSize,
            initiallyInstalled: false,
            simulatedError: .cancelled
        )

        let settings = TestModelFactory.makeSettingsModel(
            fullCatalogPack: failingCatalogPack,
            zhDictionaryPack: cancelledZhPack,
            cooccurrencePack: failingCooccurrencePack
        )
        let model = settings.catalogPacks

        model.downloadFullCatalogPack()
        for _ in 0..<40 {
            if case .failed = model.fullCatalogPackStatus { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.fullCatalogPackStatus == .failed(.checksumMismatch))
        #expect(settings.errorMessage == APIErrorMessage.message(for: .checksumMismatch))
        #expect(model.errorMessage == APIErrorMessage.message(for: .checksumMismatch))

        model.downloadCooccurrencePack()
        for _ in 0..<40 {
            if case .failed = model.cooccurrencePackStatus { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.cooccurrencePackStatus == .failed(.httpFailed(503)))
        #expect(settings.errorMessage == APIErrorMessage.message(for: .httpFailed(503)))
        #expect(model.errorMessage == APIErrorMessage.message(for: .httpFailed(503)))

        model.downloadZhDictionaryPack()
        for _ in 0..<40 {
            if case .failed = model.zhDictionaryPackStatus { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(settings.errorMessage == nil)
        #expect(model.errorMessage == nil)
    }

    @Test("词库与预测摘要按未装、下载中、校验中与已装数量准确反映状态")
    func catalogPackSummaryReflectsPackStates() async {
        let downloadingPack = CatalogPacksStaticSQLiteDataPackManager(
            status: .downloading(progress: 0.4, receivedBytes: 400, totalBytes: 1_000)
        )
        let verifyingPack = CatalogPacksStaticSQLiteDataPackManager(status: .verifying)
        let installedPack = InMemorySQLiteDataPackManager(initiallyInstalled: true)
        let uninstalledPack = InMemorySQLiteDataPackManager(initiallyInstalled: false)

        let baseline = TestModelFactory.makeCatalogPacksSettingsModel(
            fullCatalogPack: uninstalledPack,
            zhDictionaryPack: uninstalledPack,
            cooccurrencePack: InMemoryCooccurrenceDataPackManager(initiallyInstalled: false)
        )
        await baseline.refreshStatuses()
        #expect(baseline.installedPackCount == 0)
        #expect(baseline.summary == String(localized: "内置词库"))

        let twoInstalled = TestModelFactory.makeCatalogPacksSettingsModel(
            fullCatalogPack: installedPack,
            zhDictionaryPack: uninstalledPack,
            cooccurrencePack: InMemoryCooccurrenceDataPackManager(initiallyInstalled: true)
        )
        await twoInstalled.refreshStatuses()
        #expect(twoInstalled.installedPackCount == 2)
        #expect(twoInstalled.summary == String(localized: "已装 \(2) 项"))

        let verifying = TestModelFactory.makeCatalogPacksSettingsModel(
            fullCatalogPack: installedPack,
            zhDictionaryPack: verifyingPack,
            cooccurrencePack: InMemoryCooccurrenceDataPackManager(initiallyInstalled: false)
        )
        await verifying.refreshStatuses()
        #expect(verifying.summary == String(localized: "校验中…"))

        let downloading = TestModelFactory.makeCatalogPacksSettingsModel(
            fullCatalogPack: downloadingPack,
            zhDictionaryPack: verifyingPack,
            cooccurrencePack: InMemoryCooccurrenceDataPackManager(initiallyInstalled: true)
        )
        await downloading.refreshStatuses()
        #expect(downloading.summary == String(localized: "下载中…"))
    }
}

private nonisolated struct CatalogPacksStaticSQLiteDataPackManager: SQLiteDataPackManaging {
    let archiveSizeBytes: Int64 = 1_000
    let status: CooccurrenceDataPackStatus

    func currentStatus() async -> CooccurrenceDataPackStatus {
        status
    }

    func activeDatabaseURL() async -> URL? {
        nil
    }

    func install(
        onProgress: (@Sendable (CooccurrenceDataPackStatus) -> Void)?
    ) async throws(CooccurrenceDataPackError) -> CooccurrenceDataPackStatus {
        status
    }

    func cancelDownload() async {}

    func uninstall() async throws {}
}
