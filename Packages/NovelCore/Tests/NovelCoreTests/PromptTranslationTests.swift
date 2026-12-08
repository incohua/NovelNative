import Foundation
import Synchronization
import Testing

@testable import NovelCore

struct PromptTranslationTests {
    @Test("Google 翻译正确解析嵌套 JSON 分片并处理限流错误")
    func googleTranslatorParsesAndMapsErrors() async throws {
        let stub = TranslationStubHTTPClient { request in
            let url = try #require(request.url)
            #expect(url.host == "translate.googleapis.com")
            let body = #"[[["silver hair","银发",null,null,10],["blue eyes","蓝瞳",null,null,10]],null,"zh-CN"]"#
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (Data(body.utf8), response)
        }
        let translator = GooglePromptTranslator(http: stub)
        let translated = try await translator.translateChineseToEnglish("银发 蓝瞳")
        #expect(translated == "silver hair blue eyes")

        let rateLimitedStub = TranslationStubHTTPClient { request in
            let url = try #require(request.url)
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: nil)
            )
            return (Data(), response)
        }
        let rateLimitedTranslator = GooglePromptTranslator(http: rateLimitedStub)
        await #expect(throws: TranslationError.rateLimited) {
            _ = try await rateLimitedTranslator.translateChineseToEnglish("银发")
        }
    }

    @Test("Bing 翻译缓存临时 Token 并在 401 时自动刷新重试")
    func bingTranslatorCachesAndRefreshesToken() async throws {
        let authCallCount = Mutex(0)
        let translateCallCount = Mutex(0)

        let stub = TranslationStubHTTPClient { request in
            let url = try #require(request.url)
            if url.host == "edge.microsoft.com" {
                let count = authCallCount.withLock { value -> Int in
                    value += 1
                    return value
                }
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
                )
                return (Data("jwt-token-\(count)".utf8), response)
            }

            let callNumber = translateCallCount.withLock { value -> Int in
                value += 1
                return value
            }
            let authHeader = request.value(forHTTPHeaderField: "Authorization")
            if callNumber == 2 && authHeader == "Bearer jwt-token-1" {
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil)
                )
                return (Data(), response)
            }

            let payload = #"[{"translations":[{"text":"Sailor Collar","to":"en"}]}]"#
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (Data(payload.utf8), response)
        }

        let translator = BingPromptTranslator(http: stub)
        let first = try await translator.translateChineseToEnglish("水手领")
        #expect(first == "sailor collar")
        #expect(authCallCount.withLock { $0 } == 1)

        // 第二次翻译遇到 401 后自动刷新令牌并成功重试
        let second = try await translator.translateChineseToEnglish("水手领")
        #expect(second == "sailor collar")
        #expect(authCallCount.withLock { $0 } == 2)
    }

    @Test("百度翻译 MD5 签名对齐官方规范、从钥匙串读取密钥并映射错误码")
    func baiduTranslatorSignatureAndCredentials() async throws {
        // 百度翻译开放平台官方文档校验向量
        let officialSign = BaiduPromptTranslator.makeSignature(
            appID: "2015063000000001",
            query: "apple",
            salt: "1435660288",
            secretKey: "12345678"
        )
        #expect(officialSign == "f89f9594663708c1605f3d736d01d2d4")

        let emptySettingsStore = InMemoryTranslationSettingsStore()
        let emptyCredentials = InMemoryCredentialStore()
        let missingCredsTranslator = BaiduPromptTranslator(
            http: OfflineHTTPClient(),
            settingsStore: emptySettingsStore,
            credentials: emptyCredentials
        )
        await #expect(throws: TranslationError.missingCredentials) {
            _ = try await missingCredsTranslator.translateChineseToEnglish("樱花")
        }

        let settingsStore = InMemoryTranslationSettingsStore(
            settings: TranslationSettings(preferredEngine: .baidu, autoFallback: true, baiduAppID: "2015063000000001")
        )
        let credentials = InMemoryCredentialStore(tokens: [TranslationCredential.baiduSecretID: "12345678"])
        let expectedSign = BaiduPromptTranslator.makeSignature(
            appID: "2015063000000001",
            query: "樱花",
            salt: "999999",
            secretKey: "12345678"
        )

        let stub = TranslationStubHTTPClient { request in
            let url = try #require(request.url)
            #expect(request.httpMethod == "POST")
            let bodyString = String(data: try #require(request.httpBody), encoding: .utf8) ?? ""
            #expect(bodyString.contains("sign=\(expectedSign)"))
            #expect(bodyString.contains("appid=2015063000000001"))

            let payload = #"{"from":"zh","to":"en","trans_result":[{"src":"樱花","dst":"Cherry Blossoms"}]}"#
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (Data(payload.utf8), response)
        }

        let translator = BaiduPromptTranslator(
            http: stub,
            settingsStore: settingsStore,
            credentials: credentials,
            saltProvider: { "999999" }
        )
        let result = try await translator.translateChineseToEnglish("樱花")
        #expect(result == "cherry blossoms")

        let unauthorizedStub = TranslationStubHTTPClient { request in
            let url = try #require(request.url)
            let payload = #"{"error_code":"54001","error_msg":"Invalid Sign"}"#
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (Data(payload.utf8), response)
        }
        let unauthorizedTranslator = BaiduPromptTranslator(
            http: unauthorizedStub,
            settingsStore: settingsStore,
            credentials: credentials,
            saltProvider: { "999999" }
        )
        await #expect(throws: TranslationError.unauthorized) {
            _ = try await unauthorizedTranslator.translateChineseToEnglish("樱花")
        }
    }

    @Test("多引擎编排器按优先级自动降级、遵守降级开关并命中内存 LRU 缓存")
    func coordinatorFallbackAndCache() async throws {
        let appleCalls = Mutex(0)
        let bingCalls = Mutex(0)
        let googleCalls = Mutex(0)

        let appleEngine = StubTranslationEngine(kind: .apple) { _ in
            appleCalls.withLock { $0 += 1 }
            return .failure(.unavailable)
        }
        let bingEngine = StubTranslationEngine(kind: .bing) { _ in
            bingCalls.withLock { $0 += 1 }
            return .failure(.requestFailed(statusCode: 503))
        }
        let googleEngine = StubTranslationEngine(kind: .google) { _ in
            googleCalls.withLock { $0 += 1 }
            return .success("starry sky")
        }

        let settingsStore = InMemoryTranslationSettingsStore(
            settings: TranslationSettings(preferredEngine: .apple, autoFallback: true)
        )
        let coordinator = PromptTranslationCoordinator(
            settingsStore: settingsStore,
            engines: [appleEngine, bingEngine, googleEngine],
            perEngineTimeout: .seconds(2),
            maxCacheEntries: 2
        )

        let first = await coordinator.translateChineseToEnglish("星空")
        #expect(first == PromptTranslationResult(englishText: "starry sky", engine: .google))
        #expect(appleCalls.withLock { $0 } == 1)
        #expect(bingCalls.withLock { $0 } == 1)
        #expect(googleCalls.withLock { $0 } == 1)

        // 相同词条再次查询命中缓存，不重复触发网络请求
        let second = await coordinator.translateChineseToEnglish("  星空 ")
        #expect(second == PromptTranslationResult(englishText: "starry sky", engine: .google))
        #expect(googleCalls.withLock { $0 } == 1)

        // 关闭自动降级时，首选引擎不可用即直接返回 nil，不回落到下一引擎
        try settingsStore.saveSettings(TranslationSettings(preferredEngine: .apple, autoFallback: false))
        let noFallback = await coordinator.translateChineseToEnglish("星空")
        #expect(noFallback == nil)
        #expect(appleCalls.withLock { $0 } == 2)
        #expect(googleCalls.withLock { $0 } == 1)
    }

    @Test("LLMPromptTranslator 校验配置并复用 LLMService 翻译")
    func llmPromptTranslatorFlow() async throws {
        let profile = LLMProfile(
            name: "DeepSeek",
            baseURLString: "https://api.deepseek.com/v1",
            modelID: "deepseek-chat"
        )
        let profileStore = InMemoryLLMProfileStore(profiles: [profile], activeProfileID: profile.id)
        let credentials = InMemoryCredentialStore(tokens: [profile.id: "sk-test"])
        let llmService = StubLLMService(translatedResult: "floating petals")

        let translator = LLMPromptTranslator(
            llmService: llmService,
            profileStore: profileStore,
            credentials: credentials
        )
        let translated = try await translator.translateChineseToEnglish("飘落的花瓣")
        #expect(translated == "floating petals")

        try credentials.setToken(nil, for: profile.id)
        await #expect(throws: TranslationError.missingCredentials) {
            _ = try await translator.translateChineseToEnglish("飘落的花瓣")
        }
    }

    @Test("UserDefaultsTranslationSettingsStore 持久化引擎选择且不存密钥")
    func userDefaultsTranslationSettingsStoreRoundTrip() throws {
        let suiteName = "TranslationSettingsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = UserDefaultsTranslationSettingsStore(suiteName: suiteName)
        #expect(store.loadSettings() == TranslationSettings())

        let updated = TranslationSettings(
            selectionMode: .manual,
            preferredEngine: .baidu,
            autoFallback: false,
            baiduAppID: "123456"
        )
        try store.saveSettings(updated)
        #expect(store.loadSettings() == updated)
    }

    @Test("Google、Bing 与百度翻译统一映射取消、超时、网络错误与 HTTP 状态码")
    func enginesMapTransportAndHTTPStatusErrorsConsistently() async throws {
        let baiduSettings = InMemoryTranslationSettingsStore(
            settings: TranslationSettings(preferredEngine: .baidu, autoFallback: true, baiduAppID: "2015063000000001")
        )
        let baiduCredentials = InMemoryCredentialStore(tokens: [TranslationCredential.baiduSecretID: "12345678"])

        let transportCases: [(any Error, TranslationError)] = [
            (CancellationError(), .cancelled),
            (URLError(.cancelled), .cancelled),
            (URLError(.timedOut), .timedOut),
            (URLError(.notConnectedToInternet), .requestFailed(statusCode: nil)),
        ]

        for (thrownError, expectedError) in transportCases {
            let failingHTTP = TranslationStubHTTPClient { _ in
                throw thrownError
            }

            let google = GooglePromptTranslator(http: failingHTTP)
            await #expect(throws: expectedError) {
                _ = try await google.translateChineseToEnglish("银发")
            }

            let baidu = BaiduPromptTranslator(
                http: failingHTTP,
                settingsStore: baiduSettings,
                credentials: baiduCredentials,
                saltProvider: { "123456" }
            )
            await #expect(throws: expectedError) {
                _ = try await baidu.translateChineseToEnglish("银发")
            }

            // Bing 获取令牌阶段传输异常
            let bingAuthFail = BingPromptTranslator(http: failingHTTP)
            await #expect(throws: expectedError) {
                _ = try await bingAuthFail.translateChineseToEnglish("银发")
            }

            // Bing 翻译请求阶段传输异常
            let bingTranslateFailHTTP = TranslationStubHTTPClient { request in
                let url = try #require(request.url)
                if url.host == "edge.microsoft.com" {
                    let response = try #require(
                        HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
                    )
                    return (Data("jwt-token".utf8), response)
                }
                throw thrownError
            }
            let bingTranslateFail = BingPromptTranslator(http: bingTranslateFailHTTP)
            await #expect(throws: expectedError) {
                _ = try await bingTranslateFail.translateChineseToEnglish("银发")
            }
        }

        // Google HTTP 状态码映射：429 -> rateLimited，401/403/500 -> requestFailed(statusCode:)
        for (statusCode, expected) in [
            (401, TranslationError.requestFailed(statusCode: 401)),
            (403, TranslationError.requestFailed(statusCode: 403)),
            (429, TranslationError.rateLimited),
            (500, TranslationError.requestFailed(statusCode: 500)),
        ] {
            let google = GooglePromptTranslator(http: makeStatusStub(statusCode: statusCode))
            await #expect(throws: expected) {
                _ = try await google.translateChineseToEnglish("银发")
            }
        }

        // 百度 HTTP 状态码映射：非 2xx 一律 -> requestFailed(statusCode:)
        for statusCode in [401, 403, 429, 500] {
            let baidu = BaiduPromptTranslator(
                http: makeStatusStub(statusCode: statusCode),
                settingsStore: baiduSettings,
                credentials: baiduCredentials,
                saltProvider: { "123456" }
            )
            await #expect(throws: TranslationError.requestFailed(statusCode: statusCode)) {
                _ = try await baidu.translateChineseToEnglish("银发")
            }
        }

        // Bing HTTP 状态码映射：auth 500 -> requestFailed(500)；translate 401/403 清缓存并抛 unauthorized，429 -> rateLimited，500 -> requestFailed(500)
        let bingAuth500 = BingPromptTranslator(http: makeStatusStub(statusCode: 500))
        await #expect(throws: TranslationError.requestFailed(statusCode: 500)) {
            _ = try await bingAuth500.translateChineseToEnglish("银发")
        }

        for (statusCode, expected) in [
            (401, TranslationError.unauthorized),
            (403, TranslationError.unauthorized),
            (429, TranslationError.rateLimited),
            (500, TranslationError.requestFailed(statusCode: 500)),
        ] {
            let authCalls = Mutex(0)
            let http = TranslationStubHTTPClient { request in
                let url = try #require(request.url)
                if url.host == "edge.microsoft.com" {
                    authCalls.withLock { $0 += 1 }
                    let response = try #require(
                        HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
                    )
                    return (Data("jwt-token".utf8), response)
                }
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: nil)
                )
                return (Data(), response)
            }
            let bing = BingPromptTranslator(http: http)
            await #expect(throws: expected) {
                _ = try await bing.translateChineseToEnglish("银发")
            }
            // 401/403 会清 token 并触发一次刷新重试（共 2 次 auth 请求）
            let expectedAuthCalls = (statusCode == 401 || statusCode == 403) ? 2 : 1
            #expect(authCalls.withLock { $0 } == expectedAuthCalls)
        }
    }

    @Test("默认设置走自动降级，老版本 JSON 解码保持原有首选引擎与降级策略")
    func translationSettingsDefaultAutomaticAndLegacyMigration() async throws {
        let defaultSettings = TranslationSettings()
        #expect(defaultSettings.selectionMode == .automatic)
        #expect(defaultSettings.preferredEngine == .apple)
        #expect(defaultSettings.autoFallback)

        let coordinator = PromptTranslationCoordinator(
            settingsStore: InMemoryTranslationSettingsStore(settings: defaultSettings),
            engines: [
                StubTranslationEngine(kind: .apple) { _ in .failure(.unavailable) },
                StubTranslationEngine(kind: .bing) { _ in .success("silver hair girl") },
            ]
        )
        #expect(
            coordinator.orderedEngineKinds(for: defaultSettings)
                == TranslationEngineKind.defaultFallbackPriority
        )

        // 自动模式下即使残留历史手动选项，也严格走默认优先级链
        let switchedBackToAuto = TranslationSettings(
            selectionMode: .automatic,
            preferredEngine: .baidu,
            autoFallback: false,
            baiduAppID: "legacy-id"
        )
        #expect(
            coordinator.orderedEngineKinds(for: switchedBackToAuto)
                == TranslationEngineKind.defaultFallbackPriority
        )

        // 自动链测试会跳过不可用引擎并命中首个可用引擎
        let chainOutput = try await coordinator.testAutomaticChain(sampleText: "银发少女")
        #expect(chainOutput.result == PromptTranslationResult(englishText: "silver hair girl", engine: .bing))
        #expect(chainOutput.elapsedMilliseconds >= 1)

        // 老版本 JSON：Apple + autoFallback=true 迁移为 automatic
        let legacyDefaultJSON = #"{"preferredEngine":"apple","autoFallback":true,"baiduAppID":"app-1"}"#
        let decodedLegacyDefault = try JSONDecoder().decode(
            TranslationSettings.self,
            from: Data(legacyDefaultJSON.utf8)
        )
        #expect(decodedLegacyDefault.selectionMode == .automatic)
        #expect(decodedLegacyDefault.preferredEngine == .apple)
        #expect(decodedLegacyDefault.autoFallback)
        #expect(decodedLegacyDefault.baiduAppID == "app-1")

        // 老版本 JSON：Apple + autoFallback=false 迁移为 manual，保持不降级行为
        let legacyAppleOnlyJSON = #"{"preferredEngine":"apple","autoFallback":false,"baiduAppID":""}"#
        let decodedLegacyAppleOnly = try JSONDecoder().decode(
            TranslationSettings.self,
            from: Data(legacyAppleOnlyJSON.utf8)
        )
        #expect(decodedLegacyAppleOnly.selectionMode == .manual)
        #expect(decodedLegacyAppleOnly.preferredEngine == .apple)
        #expect(!decodedLegacyAppleOnly.autoFallback)
        #expect(coordinator.orderedEngineKinds(for: decodedLegacyAppleOnly) == [.apple])

        // 老版本 JSON：显式选过非 Apple 引擎迁移为 manual，保持首选顺序与降级开关
        let legacyBingJSON = #"{"preferredEngine":"bing","autoFallback":true,"baiduAppID":"app-2"}"#
        let decodedLegacyBing = try JSONDecoder().decode(
            TranslationSettings.self,
            from: Data(legacyBingJSON.utf8)
        )
        #expect(decodedLegacyBing.selectionMode == .manual)
        #expect(decodedLegacyBing.preferredEngine == .bing)
        #expect(decodedLegacyBing.autoFallback)
        #expect(decodedLegacyBing.baiduAppID == "app-2")
        #expect(
            coordinator.orderedEngineKinds(for: decodedLegacyBing)
                == [.bing, .apple, .baidu, .google, .llm]
        )

        // 新版本显式手动选 Apple + autoFallback=true 编解码后仍保持 manual
        let explicitManualApple = TranslationSettings(
            selectionMode: .manual,
            preferredEngine: .apple,
            autoFallback: true
        )
        let encoded = try JSONEncoder().encode(explicitManualApple)
        let roundTripped = try JSONDecoder().decode(TranslationSettings.self, from: encoded)
        #expect(roundTripped == explicitManualApple)
    }

    private func makeStatusStub(statusCode: Int) -> TranslationStubHTTPClient {
        TranslationStubHTTPClient { request in
            let url = try #require(request.url)
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: nil)
            )
            return (Data(), response)
        }
    }
}

private struct TranslationStubHTTPClient: HTTPClient {
    let handler: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await handler(request)
    }
}

private struct StubTranslationEngine: PromptTranslationEngine {
    let kind: TranslationEngineKind
    let handler: @Sendable (String) async -> Result<String, TranslationError>

    func translateChineseToEnglish(_ text: String) async throws(TranslationError) -> String {
        switch await handler(text) {
        case .success(let translated):
            return translated
        case .failure(let error):
            throw error
        }
    }
}

private struct StubLLMService: LLMService {
    let translatedResult: String

    func fetchModels(profile: LLMProfile, apiKey: String) async throws(LLMError) -> [String] {
        ["deepseek-chat"]
    }

    func testConnection(profile: LLMProfile, apiKey: String) async throws(LLMError) -> TimeInterval {
        0.1
    }

    func transformPrompt(
        _ prompt: String,
        action: LLMPromptAction,
        isNegative: Bool,
        profile: LLMProfile,
        apiKey: String
    ) async throws(LLMError) -> String {
        translatedResult
    }

    func transformPrompt(
        _ prompt: String,
        systemPrompt: String,
        profile: LLMProfile,
        apiKey: String
    ) async throws(LLMError) -> String {
        translatedResult
    }

    func transformPromptWithCustomInstruction(
        _ prompt: String,
        instruction: String,
        isNegative: Bool,
        profile: LLMProfile,
        apiKey: String
    ) async throws(LLMError) -> String {
        translatedResult
    }

    func reversePrompt(
        from image: LLMImageInput,
        systemPrompt: String,
        profile: LLMProfile,
        apiKey: String
    ) async throws(LLMError) -> String {
        translatedResult
    }

    func translateChineseToEnglish(
        _ text: String,
        profile: LLMProfile,
        apiKey: String
    ) async throws(LLMError) -> String {
        translatedResult
    }
}
