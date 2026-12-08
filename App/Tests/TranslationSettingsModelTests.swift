import Foundation
import NovelCore
import Synchronization
import Testing
import Translation

@testable import NovelNative

@MainActor
struct TranslationSettingsModelTests {
    @Test("翻译引擎默认自动策略、支持二级指定持久化与百度密钥写入钥匙串并支持一键测试")
    func translationSettingsAndTestFlow() async throws {
        let credentials = InMemoryCredentialStore()
        let translationStore = InMemoryTranslationSettingsStore()
        let coordinator = PromptTranslationCoordinator(
            settingsStore: translationStore,
            engines: [
                TranslationStubEngine(kind: .bing, translated: "bing silver hair girl"),
                TranslationStubEngine(kind: .baidu, translated: "silver hair girl"),
            ]
        )
        let model = TestModelFactory.makeTranslationSettingsModel(
            credentials: credentials,
            settingsStore: translationStore,
            coordinator: coordinator
        )
        model.load()

        // 新安装默认自动策略，展示 Apple 离线包行，测速走自动降级链
        #expect(model.selectionMode == .automatic)
        #expect(model.strategySummary == String(localized: "自动"))
        #expect(model.showsApplePackRow)

        await model.testTranslation(sampleText: "银发少女")
        if case .succeeded(let english, let engine, let ms) = model.testResult {
            #expect(english == "bing silver hair girl")
            #expect(engine == .bing)
            #expect(ms >= 1)
        } else {
            Issue.record("预期自动策略测试翻译成功")
        }

        // 手动指定百度翻译并关闭降级
        model.selectManualEngine(.baidu)
        model.autoFallback = false
        model.baiduAppID = "20260001"
        model.baiduSecretKey = "test-secret"
        model.saveBaiduCredentials()

        #expect(model.selectionMode == .manual)
        #expect(model.strategySummary == TranslationEngineLabels.title(for: .baidu))
        #expect(!model.showsApplePackRow)

        let persisted = translationStore.loadSettings()
        #expect(persisted.selectionMode == .manual)
        #expect(persisted.preferredEngine == .baidu)
        #expect(!persisted.autoFallback)
        #expect(persisted.baiduAppID == "20260001")
        #expect(try credentials.token(for: TranslationCredential.baiduSecretID) == "test-secret")

        await model.testTranslation(sampleText: "银发少女")
        if case .succeeded(let english, let engine, let ms) = model.testResult {
            #expect(english == "silver hair girl")
            #expect(engine == .baidu)
            #expect(ms >= 1)
        } else {
            Issue.record("预期测试翻译成功")
        }

        // 切回自动策略时保留历史手动选项，并恢复展示 Apple 离线包行
        model.selectAutomatic()
        #expect(model.selectionMode == .automatic)
        #expect(model.strategySummary == String(localized: "自动"))
        #expect(model.showsApplePackRow)
        #expect(translationStore.loadSettings().selectionMode == .automatic)
        #expect(translationStore.loadSettings().preferredEngine == .baidu)
    }

    @Test("Apple 离线语言包下载状态由 TranslationSettingsModel 托管，结束后重置配置且支持重复触发与状态刷新")
    func applePackDownloadStateLifecycle() async {
        let statusBox = Mutex<LanguageAvailability.Status>(.supported)
        let model = TestModelFactory.makeTranslationSettingsModel(
            applePackStatusProvider: {
                statusBox.withLock { $0 }
            }
        )

        await model.refreshApplePackStatus()
        #expect(model.applePackStatus == .supported)
        #expect(!model.isPreparingApplePack)
        #expect(model.applePackDownloadConfiguration == nil)

        // 首次触发下载：生成全新配置并进入准备态
        model.requestApplePackDownload()
        let firstConfig = model.applePackDownloadConfiguration
        #expect(firstConfig != nil)
        #expect(model.isPreparingApplePack)

        // 尚未完成时再次触发会 invalidate 提升 version，保证 SwiftUI 重新调度
        model.requestApplePackDownload()
        let secondConfig = model.applePackDownloadConfiguration
        #expect(secondConfig != nil)
        #expect(secondConfig != firstConfig)

        // 模拟未装完提前结束（例如取消弹窗）：重置 configuration 与 preparing，允许再次点击下载
        let cancelledGen = model.beginApplePackPreparation()
        await model.finishApplePackPreparation(generation: cancelledGen)
        #expect(!model.isPreparingApplePack)
        #expect(model.applePackDownloadConfiguration == nil)
        #expect(model.applePackStatus == .supported)

        // 再次点击下载并完成安装：状态自动切换为已就绪，且已就绪后再次调用不会再触发
        model.requestApplePackDownload()
        let retryGen = model.beginApplePackPreparation()
        statusBox.withLock { $0 = .installed }
        await model.finishApplePackPreparation(generation: retryGen)
        #expect(!model.isPreparingApplePack)
        #expect(model.applePackDownloadConfiguration == nil)
        #expect(model.applePackStatus == .installed)

        model.requestApplePackDownload()
        #expect(model.applePackDownloadConfiguration == nil)
        #expect(!model.isPreparingApplePack)
    }
}

private nonisolated struct TranslationStubEngine: PromptTranslationEngine {
    let kind: TranslationEngineKind
    let translated: String

    func translateChineseToEnglish(_ text: String) async throws(NovelCore.TranslationError) -> String {
        translated
    }
}
