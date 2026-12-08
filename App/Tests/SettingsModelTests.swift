import Foundation
import NovelCore
import Synchronization
import Testing

@testable import NovelNative

@MainActor
struct SettingsModelTests {
    @Test("保存官方草稿时去掉首尾空白并更新激活状态")
    func saveOfficialDraftTrimsToken() throws {
        let credentials = InMemoryCredentialStore()
        let model = TestModelFactory.makeSettingsModel(credentials: credentials)
        model.load()
        #expect(!model.hasConfiguredActiveToken)

        let saved = model.saveDraft(.official(existingToken: "  pst-abc \n"))

        #expect(saved)
        #expect(try credentials.token(for: ServerProfile.official.id) == "pst-abc")
        #expect(model.hasConfiguredActiveToken)
        #expect(model.errorMessage == nil)
    }

    @Test("清空官方 Token 后保存会移除钥匙串记录")
    func saveEmptyTokenDeletesStoredCredential() throws {
        let credentials = InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-old"])
        let model = TestModelFactory.makeSettingsModel(credentials: credentials)
        model.load()
        #expect(model.hasConfiguredActiveToken)

        let saved = model.saveDraft(.official(existingToken: "   "))

        #expect(saved)
        #expect(try credentials.token(for: ServerProfile.official.id) == nil)
        #expect(!model.hasConfiguredActiveToken)
    }

    @Test("新增自定义服务器要求 HTTPS，保存后自动选中并在删除时回退官方")
    func customServerLifecycle() throws {
        let credentials = InMemoryCredentialStore()
        let servers = InMemoryServerProfileStore()
        let model = TestModelFactory.makeSettingsModel(credentials: credentials, servers: servers)
        model.load()

        var invalidDraft = ServerEditorDraft.newCustom()
        invalidDraft.name = "非安全节点"
        invalidDraft.baseURLString = "http://example.com"
        invalidDraft.token = "pst-custom"
        #expect(!model.saveDraft(invalidDraft))
        #expect(model.errorMessage != nil)

        var validDraft = ServerEditorDraft.newCustom()
        validDraft.name = "自建节点"
        validDraft.baseURLString = "https://nai.example.com/"
        validDraft.token = "pst-custom"
        #expect(model.saveDraft(validDraft))
        #expect(model.activeServerID == validDraft.id)
        #expect(model.profiles.count == 2)
        #expect(try credentials.token(for: validDraft.id) == "pst-custom")

        model.deleteServer(id: validDraft.id)
        #expect(model.activeServerID == ServerProfile.official.id)
        #expect(model.profiles.count == 1)
        #expect(try credentials.token(for: validDraft.id) == nil)
    }

    @Test("官方订阅刷新与连接测试可解析 Anlas 与 Opus 状态")
    func subscriptionRefreshAndConnectionTest() async throws {
        let credentials = InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-opus"])
        let http = SettingsStubHTTPClient { request in
            let payload = """
                {
                  "tier": 3,
                  "active": true,
                  "expiresAt": 1893456000,
                  "trainingStepsLeft": {
                    "fixedTrainingStepsLeft": 8000,
                    "purchasedTrainingSteps": 420
                  }
                }
                """
            let url = request.url ?? ServerProfile.official.baseURL
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (Data(payload.utf8), response)
        }

        let model = TestModelFactory.makeSettingsModel(credentials: credentials, http: http)
        model.load()

        await model.refreshSubscription()
        #expect(model.subscription?.totalAnlas == 8_420)
        #expect(model.subscription?.isOpus == true)

        await model.testConnection(for: .official(existingToken: "pst-opus"))
        if case .succeeded(let ms) = model.connectionTestResult {
            #expect(ms >= 1)
        } else {
            Issue.record("预期连接测试成功，实际为 \(String(describing: model.connectionTestResult))")
        }
    }

    @Test("兼容官方协议的自定义中转自动解析点数与实时浮点 V5 百分比，不支持的中转静默隐藏")
    func customRelaySubscriptionRefreshAndSilentFallback() async throws {
        let credentials = InMemoryCredentialStore()
        let servers = InMemoryServerProfileStore()
        let http = SettingsStubHTTPClient { request in
            let url = try #require(request.url)
            if url.host() == "supported.relay.example",
                url.path() == "/user/subscription" || url.path() == "/v1/user/subscription"
            {
                let payload = """
                    {
                      "tier": 3,
                      "active": true,
                      "expiresAt": 1799221653,
                      "trainingStepsLeft": {
                        "fixedTrainingStepsLeft": 2500,
                        "purchasedTrainingSteps": 0
                      },
                      "usage": {
                        "percent": 24.98114338308571,
                        "isNegative": false,
                        "timeUntilNextPercent": 31552
                      }
                    }
                    """
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
                )
                return (Data(payload.utf8), response)
            }
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)
            )
            return (Data(#"{"error":"not found."}"#.utf8), response)
        }

        let model = TestModelFactory.makeSettingsModel(credentials: credentials, servers: servers, http: http)
        model.load()

        var supportedDraft = ServerEditorDraft.newCustom()
        supportedDraft.name = "共享中转"
        supportedDraft.baseURLString = "https://supported.relay.example"
        supportedDraft.token = "sk-relay-ok"
        #expect(model.saveDraft(supportedDraft))
        #expect(model.supportsSubscriptionForActiveProfile)

        await model.refreshSubscription(silent: true)
        #expect(model.subscription?.totalAnlas == 2_500)
        #expect(model.subscription?.isOpus == true)
        #expect(model.subscription?.signedUsagePercent == 25)
        #expect(model.hasSubscriptionMetrics)
        #expect(model.errorMessage == nil)

        var v1SupportedDraft = ServerEditorDraft.newCustom()
        v1SupportedDraft.name = "共享中转 v1"
        v1SupportedDraft.baseURLString = "https://supported.relay.example/v1"
        v1SupportedDraft.apiStyle = .openAIImages
        v1SupportedDraft.token = "sk-relay-v1"
        #expect(model.saveDraft(v1SupportedDraft))
        #expect(model.supportsSubscriptionForActiveProfile)
        await model.refreshSubscription(silent: true)
        #expect(model.subscription?.totalAnlas == 2_500)
        #expect(model.subscription?.signedUsagePercent == 25)
        #expect(model.errorMessage == nil)

        var unsupportedDraft = ServerEditorDraft.newCustom()
        unsupportedDraft.name = "普通中转"
        unsupportedDraft.baseURLString = "https://plain.relay.example"
        unsupportedDraft.token = "sk-relay-plain"
        #expect(model.saveDraft(unsupportedDraft))
        #expect(model.subscription == nil)

        await model.refreshSubscription(silent: true)
        #expect(model.subscription == nil)
        #expect(!model.hasSubscriptionMetrics)
        #expect(model.errorMessage == nil)
    }

    @Test("请求超时配置支持范围钳制持久化，且自定义服务测试连接零扣点探测正常")
    func timeoutPreferenceAndCustomServerProbe() async throws {
        let suiteName = "SettingsTimeoutTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let credentials = InMemoryCredentialStore()
        let servers = InMemoryServerProfileStore()
        let http = SettingsStubHTTPClient { request in
            let url = try #require(request.url)
            if url.path == "/novelai/ai/generate-image" {
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 422, httpVersion: nil, headerFields: nil)
                )
                return (Data(#"{"detail":"Field required"}"#.utf8), response)
            }
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (Data(#"{"error":"File not found"}"#.utf8), response)
        }

        let model = TestModelFactory.makeSettingsModel(
            credentials: credentials,
            servers: servers,
            http: http,
            userDefaults: defaults
        )
        model.load()
        #expect(model.requestTimeoutSeconds == 180)

        model.requestTimeoutSeconds = 999
        #expect(model.requestTimeoutSeconds == 600)
        model.requestTimeoutSeconds = 240

        var okDraft = ServerEditorDraft.newCustom()
        okDraft.name = "中转服务"
        okDraft.baseURLString = "https://relay.example.com/novelai/ai/generate-image"
        okDraft.token = "sk-test"

        await model.testConnection(for: okDraft)
        if case .succeeded = model.connectionTestResult {
            // 预期通过
        } else {
            Issue.record("预期 422 空体校验判定连接成功，实际为 \(String(describing: model.connectionTestResult))")
        }

        #expect(model.saveDraft(okDraft))
        #expect(model.activeProfile.baseURL.absoluteString == "https://relay.example.com/novelai")
        let client = try model.makeActiveAPIClient()
        #expect(client.timeoutInterval == 240)

        var badPathDraft = ServerEditorDraft.newCustom()
        badPathDraft.name = "漏填前缀"
        badPathDraft.baseURLString = "https://relay.example.com"
        badPathDraft.token = "sk-test"
        await model.testConnection(for: badPathDraft)
        if case .failed(let message) = model.connectionTestResult {
            #expect(message == APIErrorMessage.message(for: .http(status: 404, message: nil)))
        } else {
            Issue.record("预期漏填路径返回失败提示")
        }
    }

    @Test("变更 AI 模型配置后通过协调回调自动清理翻译缓存")
    func llmMutationClearsTranslationCache() async throws {
        let translationStore = InMemoryTranslationSettingsStore(
            settings: TranslationSettings(selectionMode: .manual, preferredEngine: .llm, autoFallback: false)
        )
        let countingEngine = SettingsCountingTranslationEngine()
        let coordinator = PromptTranslationCoordinator(
            settingsStore: translationStore,
            engines: [countingEngine]
        )
        let model = TestModelFactory.makeSettingsModel(
            translationSettingsStore: translationStore,
            translationCoordinator: coordinator
        )
        model.load()

        let first = await coordinator.translateChineseToEnglish("银发少女")
        #expect(first?.englishText == "silver hair girl")
        #expect(countingEngine.callCount == 1)

        // 命中缓存，不重复调用引擎
        _ = await coordinator.translateChineseToEnglish("银发少女")
        #expect(countingEngine.callCount == 1)

        // 保存新 LLM 配置后触发 onConfigurationChanged -> translation.clearCache()
        var draft = LLMProfileDraft.newProfile()
        draft.name = "DeepSeek"
        draft.baseURLString = "https://api.deepseek.com/v1"
        draft.apiKey = "sk-test"
        draft.modelID = "deepseek-chat"
        #expect(model.llm.saveDraft(draft))

        // 等待 clearCache 异步任务完成后再次翻译应重新调用引擎
        for _ in 0..<40 {
            _ = await coordinator.translateChineseToEnglish("银发少女")
            if countingEngine.callCount == 2 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(countingEngine.callCount == 2)
    }

    @Test("刷新订阅在途切服立即复位 isRefreshingSubscription，避免刷新按钮永久锁死")
    func switchingServerDuringInFlightSubscriptionRefreshResetsLoadingFlag() async throws {
        let relay = try ServerProfile.custom(name: "中转", baseURLString: "https://relay.example.com")
        let servers = InMemoryServerProfileStore()
        try servers.saveCustomProfiles([relay])
        let credentials = InMemoryCredentialStore()
        try credentials.setToken("pst-official", for: ServerProfile.official.id)
        try credentials.setToken("sk-relay", for: relay.id)

        let gate = SettingsAsyncGate()
        let http = SettingsStubHTTPClient { request in
            await gate.wait()
            let url = try #require(request.url)
            let resp = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            let body = Data(
                #"{"tier":3,"active":true,"expiresAt":1799221653,"trainingStepsLeft":{"fixedTrainingStepsLeft":1000,"purchasedTrainingSteps":0}}"#
                    .utf8
            )
            return (body, resp)
        }

        let model = TestModelFactory.makeSettingsModel(
            credentials: credentials,
            servers: servers,
            http: http
        )
        model.load()

        let refreshTask = Task {
            await model.refreshSubscription()
        }
        for _ in 0..<40 {
            if model.isRefreshingSubscription { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.isRefreshingSubscription)

        // 在官方订阅请求挂起期间切换服务端：必须立刻解除 loading 锁定，且旧响应回来不得污染新服
        model.selectServer(relay.id)
        #expect(!model.isRefreshingSubscription)

        gate.release()
        await refreshTask.value
        #expect(!model.isRefreshingSubscription)
        #expect(model.subscription == nil)
    }
}

private nonisolated final class SettingsAsyncGate: Sendable {
    private struct State: Sendable {
        var released = false
        var continuation: CheckedContinuation<Void, Never>?
    }

    private let state = Mutex(State())

    func wait() async {
        await withCheckedContinuation { continuation in
            let immediate = state.withLock { current -> Bool in
                if current.released {
                    return true
                }
                current.continuation = continuation
                return false
            }
            if immediate {
                continuation.resume()
            }
        }
    }

    func release() {
        let pending = state.withLock { current -> CheckedContinuation<Void, Never>? in
            current.released = true
            let cont = current.continuation
            current.continuation = nil
            return cont
        }
        pending?.resume()
    }
}

private struct SettingsStubHTTPClient: HTTPClient {
    let handler: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await handler(request)
    }
}

private nonisolated final class SettingsCountingTranslationEngine: PromptTranslationEngine, @unchecked Sendable {
    let kind: TranslationEngineKind = .llm
    private let countBox = Mutex(0)

    var callCount: Int {
        countBox.withLock { $0 }
    }

    func translateChineseToEnglish(_ text: String) async throws(NovelCore.TranslationError) -> String {
        countBox.withLock { $0 += 1 }
        return "silver hair girl"
    }
}
