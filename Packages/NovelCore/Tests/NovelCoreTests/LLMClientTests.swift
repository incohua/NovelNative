import Foundation
import Synchronization
import Testing

@testable import NovelCore

struct LLMClientTests {
    @Test("LLMProfile 校验规范化 OpenAI 兼容网关地址并剥离误填接口后缀")
    func profileEndpointNormalization() throws {
        let openAI = try LLMProfile.validated(
            name: "OpenAI",
            baseURLString: "https://api.openai.com/",
            modelID: "gpt-4o-mini"
        )
        #expect(openAI.baseURLString == "https://api.openai.com/v1")
        let openAIComponents = try openAI.endpointComponents()
        #expect(openAIComponents.scheme == "https")
        #expect(openAIComponents.host == "api.openai.com")
        #expect(openAIComponents.port == 443)
        #expect(openAIComponents.basePath == "/v1")

        let openRouter = try LLMProfile.validated(
            name: "OpenRouter",
            baseURLString: "https://openrouter.ai/api/v1/chat/completions",
            modelID: "deepseek/deepseek-chat"
        )
        #expect(openRouter.baseURLString == "https://openrouter.ai/api/v1")
        #expect(try openRouter.endpointComponents().basePath == "/api/v1")

        let gemini = try LLMProfile.validated(
            name: "Gemini",
            baseURLString: "https://generativelanguage.googleapis.com/v1beta/openai/models",
            modelID: "gemini-2.5-flash"
        )
        #expect(gemini.baseURLString == "https://generativelanguage.googleapis.com/v1beta/openai")

        let customPort = try LLMProfile.validated(
            name: "Custom",
            baseURLString: "https://llm.example.com:8443/gateway/v1/",
            modelID: "my-model",
            temperature: 2.5,
            maxTokens: 100
        )
        #expect(customPort.baseURLString == "https://llm.example.com:8443/gateway/v1")
        #expect(try customPort.endpointComponents().port == 8443)
        #expect(customPort.temperature == 1.5)
        #expect(customPort.maxTokens == 256)
    }

    @Test(
        "LLMProfile 拒绝非 HTTPS、空白名称与非法地址",
        arguments: [
            ("http://api.openai.com/v1", LLMError.insecureScheme),
            ("not a url", LLMError.invalidBaseURL),
            ("https://example.com/index.html", LLMError.invalidBaseURL),
            ("https://example.com/v1?key=123", LLMError.invalidBaseURL),
        ]
    )
    func profileRejectsInvalidEndpoints(urlString: String, expectedError: LLMError) {
        #expect(throws: expectedError) {
            _ = try LLMProfile.validated(name: "测试", baseURLString: urlString, modelID: "gpt-4o")
        }
    }

    @Test("LLMProfile 校验空名称与空模型 ID")
    func profileRejectsEmptyFields() throws {
        #expect(throws: LLMError.emptyName) {
            _ = try LLMProfile.validated(name: "   ", baseURLString: "https://api.openai.com/v1", modelID: "gpt-4o")
        }
        #expect(throws: LLMError.missingModel) {
            _ = try LLMProfile.validated(name: "DeepSeek", baseURLString: "https://api.deepseek.com", modelID: "  ")
        }

        let probeDraft = try LLMProfile.validated(
            name: "DeepSeek",
            baseURLString: "https://api.deepseek.com",
            modelID: "",
            requireModelID: false
        )
        #expect(probeDraft.baseURLString == "https://api.deepseek.com/v1")
    }

    @Test("OpenAILLMClient 输出清洗会移除推理标签、代码块、前缀与引号")
    func sanitizePromptAndTranslationOutputs() {
        let rawWithThink = """
            <think>
            用户想要白发少女站在雪地里的提示词，我需要按 Danbooru 顺序排列。
            </think>
            ```text
            Prompt: "1girl, silver hair，snowing, winter coat, soft lighting"
            ```
            """
        let cleanedPrompt = OpenAILLMClient.sanitizePromptOutput(rawWithThink)
        #expect(cleanedPrompt == "1girl, silver hair, snowing, winter coat, soft lighting")

        let bulleted = """
            - 1girl
            * blue eyes
            • sailor collar
            """
        #expect(OpenAILLMClient.sanitizePromptOutput(bulleted) == "1girl, blue eyes, sailor collar")

        let rawTranslation = "<think>thinking...</think> 英文标签：「silver hair, white hair.」"
        #expect(OpenAILLMClient.sanitizeTranslationOutput(rawTranslation) == "silver hair")
    }

    @Test("UserDefaultsLLMProfileStore 持久化多配置与当前选中项且不保存密钥")
    func userDefaultsLLMProfileStorePersistence() throws {
        let suiteName = "LLMProfileStoreTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = UserDefaultsLLMProfileStore(suiteName: suiteName)
        let first = LLMProfile(
            name: "DeepSeek",
            baseURLString: "https://api.deepseek.com/v1",
            modelID: "deepseek-chat",
            temperature: 0.6,
            maxTokens: 600,
            customSystemPrompt: "Custom prompt"
        )
        let second = LLMProfile(
            name: "OpenRouter",
            baseURLString: "https://openrouter.ai/api/v1",
            modelID: "openai/gpt-4o-mini"
        )

        try store.saveProfiles([first, second])
        store.setActiveProfileID(second.id)

        let loaded = try store.profiles()
        #expect(loaded == [first, second])
        #expect(try store.activeProfile() == second)

        try store.saveProfiles([first])
        #expect(try store.activeProfile() == first)
    }

    @Test("UserDefaultsLLMProfileStore 逐条容错跳过损坏配置并允许继续保存")
    func userDefaultsLLMProfileStoreSkipsCorruptedElement() throws {
        let suiteName = "LLMProfileStoreTests.Lossy.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let healthy = LLMProfile(
            name: "DeepSeek",
            baseURLString: "https://api.deepseek.com/v1",
            modelID: "deepseek-chat"
        )
        let healthyJSON = try String(decoding: JSONEncoder().encode(healthy), as: UTF8.self)
        let mixedPayload = Data("[\(healthyJSON), {\"broken\": true}]".utf8)
        defaults.set(mixedPayload, forKey: "com.incohua.novelnative.llm.profiles")

        let store = UserDefaultsLLMProfileStore(suiteName: suiteName)
        #expect(try store.profiles() == [healthy])

        defaults.set(Data("corrupted".utf8), forKey: "com.incohua.novelnative.llm.profiles")
        #expect(try store.profiles().isEmpty)
        try store.saveProfiles([healthy])
        #expect(try store.profiles() == [healthy])
    }

    @Test("LLMPromptAction 为正负向与不同动作提供对应默认系统指令")
    func promptActionSystemPrompts() {
        let positiveGenerate = LLMPromptAction.generate.defaultSystemPrompt(isNegative: false)
        let negativeGenerate = LLMPromptAction.generate.defaultSystemPrompt(isNegative: true)
        let refine = LLMPromptAction.refine.defaultSystemPrompt(isNegative: false)
        let simplify = LLMPromptAction.simplify.defaultSystemPrompt(isNegative: false)

        #expect(positiveGenerate != negativeGenerate)
        #expect(positiveGenerate != refine)
        #expect(refine != simplify)
        #expect(!LLMPromptAction.translationSystemPrompt.isEmpty)
    }

    @Test("OpenAILLMClient 输出清洗兼容多种推理块、包装 JSON、多行文本且保留 NovelAI 权重花括号")
    func sanitizeAdvancedFormattingAndReasoningBlocks() {
        let withThought = "<thought>分析语义</thought>\nTranslation:\n  silver hair girl.\n"
        #expect(OpenAILLMClient.sanitizeTranslationOutput(withThought) == "silver hair girl")

        let wrappedJSON = """
            ```json
            {"translation": "silver hair, white hair"}
            ```
            """
        #expect(OpenAILLMClient.sanitizeTranslationOutput(wrappedJSON) == "silver hair")

        let promptJSON = #"{"tags": ["1girl", "silver hair", "blue eyes"]}"#
        #expect(OpenAILLMClient.sanitizePromptOutput(promptJSON) == "1girl, silver hair, blue eyes")

        // NovelAI 权重花括号并非合法 JSON，不得被误拆
        #expect(OpenAILLMClient.sanitizePromptOutput("{silver hair}") == "{silver hair}")

        // 首段为空逗号时自动取首个非空词条；尾部未闭合 <think> 不影响前置有效内容
        #expect(OpenAILLMClient.sanitizeTranslationOutput(", , silver hair; <think>truncated") == "silver hair")
    }

    @Test("容错 JSON 解析支持第三方代理缺失元数据、null finish_reason、未知 service_tier 与外层 data 包装")
    func resilientParsingForNonStandardThirdPartyPayloads() throws {
        let minimalJSON = """
            {
              "service_tier": "on_demand",
              "usage": {"prompt": 12},
              "choices": [
                {
                  "finish_reason": null,
                  "message": {
                    "content": "silver hair"
                  }
                }
              ]
            }
            """
        let minimal = try OpenAILLMClient.parseChatCompletionPayload(from: Data(minimalJSON.utf8))
        #expect(minimal.hasChoices)
        #expect(minimal.content == "silver hair")
        #expect(minimal.finishReason == nil)

        let wrappedEnvelopeJSON = """
            {
              "code": 0,
              "data": {
                "choices": [
                  {
                    "message": {
                      "reasoning_content": "thinking...",
                      "content": "1girl, silver hair"
                    },
                    "finish_reason": "stop"
                  }
                ]
              }
            }
            """
        let wrapped = try OpenAILLMClient.parseChatCompletionPayload(from: Data(wrappedEnvelopeJSON.utf8))
        #expect(wrapped.hasChoices)
        #expect(wrapped.content == "1girl, silver hair")
        #expect(wrapped.hasReasoning)

        let ssePayload = """
            data: {"choices":[{"delta":{"content":"silver "}}]}

            data: {"choices":[{"delta":{"content":"hair"},"finish_reason":"stop"}]}

            data: [DONE]
            """
        let sse = try OpenAILLMClient.parseChatCompletionPayload(from: Data(ssePayload.utf8))
        #expect(sse.hasChoices)
        #expect(sse.content == "silver hair")
        #expect(sse.finishReason == "stop")
    }

    @Test("容错 JSON 解析支持数组形式 content 分块并自动跳过 thinking/reasoning 块")
    func resilientParsingForArrayContentParts() throws {
        let arrayPartsJSON = """
            {
              "choices": [
                {
                  "message": {
                    "role": "assistant",
                    "content": [
                      {"type": "thinking", "thinking": "Internal chain of thought"},
                      {"type": "text", "text": "silver hair girl"}
                    ]
                  }
                }
              ]
            }
            """
        let parsed = try OpenAILLMClient.parseChatCompletionPayload(from: Data(arrayPartsJSON.utf8))
        #expect(parsed.hasChoices)
        #expect(parsed.hasReasoning)
        #expect(parsed.content == "silver hair girl")

        let outputTextJSON = """
            {
              "choices": [
                {
                  "message": {
                    "content": [
                      {"type": "output_text", "text": "1girl, blue eyes"}
                    ]
                  }
                }
              ]
            }
            """
        let outputParsed = try OpenAILLMClient.parseChatCompletionPayload(from: Data(outputTextJSON.utf8))
        #expect(outputParsed.content == "1girl, blue eyes")
    }

    @Test("LLM 翻译提高 token 预算并在推理模型首次耗尽预算时自动扩容重试")
    func translationTokenBudgetAndReasoningExpansionRetry() async throws {
        let capturedBodies = Mutex<[CapturedChatRequest]>([])
        let http = LLMStubHTTPClient { request in
            let url = try #require(request.url)
            let bodyData = try #require(request.httpBody)
            let parsedRequest = try CapturedChatRequest.decode(from: bodyData)
            let attemptIndex = capturedBodies.withLock { list -> Int in
                list.append(parsedRequest)
                return list.count
            }

            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            if attemptIndex == 1 {
                let exhausted = """
                    {
                      "choices": [
                        {
                          "finish_reason": "length",
                          "message": {
                            "reasoning_content": "thinking very carefully about anime tags...",
                            "content": ""
                          }
                        }
                      ]
                    }
                    """
                return (Data(exhausted.utf8), response)
            }
            let succeeded = """
                {
                  "choices": [
                    {
                      "finish_reason": "stop",
                      "message": {
                        "reasoning_content": "done",
                        "content": "<think>short</think> silver hair girl"
                      }
                    }
                  ]
                }
                """
            return (Data(succeeded.utf8), response)
        }

        let profile = LLMProfile(
            name: "DeepSeek R1",
            baseURLString: "https://api.deepseek.com/v1",
            modelID: "deepseek-reasoner",
            maxTokens: 256
        )
        let client = OpenAILLMClient(http: http)
        let translated = try await client.translateChineseToEnglish("银发少女", profile: profile, apiKey: "sk-test")

        #expect(translated == "silver hair girl")
        let attempts = capturedBodies.withLock { $0 }
        #expect(attempts.count == 2)
        // profile.maxTokens = 256 时翻译预算至少抬升至 512，扩容重试时翻倍至 1024
        #expect(attempts[0].maxTokens == 512)
        #expect(attempts[1].maxTokens == 1024)
    }

    @Test("LLM 翻译遵守更高的 profile.maxTokens 并在代理拒绝 max_tokens 时自动切回 max_completion_tokens")
    func parameterFallbackFromMaxTokensToMaxCompletionTokens() async throws {
        let capturedBodies = Mutex<[CapturedChatRequest]>([])
        let http = LLMStubHTTPClient { request in
            let url = try #require(request.url)
            let bodyData = try #require(request.httpBody)
            let parsedRequest = try CapturedChatRequest.decode(from: bodyData)
            let attemptIndex = capturedBodies.withLock { list -> Int in
                list.append(parsedRequest)
                return list.count
            }

            if attemptIndex == 1 {
                let badRequest = try #require(
                    HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: nil)
                )
                return (
                    Data(
                        #"{"error":{"message":"Unsupported parameter: max_tokens","type":"invalid_request_error"}}"#
                            .utf8),
                    badRequest
                )
            }

            let ok = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (
                Data(#"{"choices":[{"message":{"content":"sailor collar"}}]}"#.utf8),
                ok
            )
        }

        let profile = LLMProfile(
            name: "O3 Relay",
            baseURLString: "https://relay.example.com/v1",
            modelID: "o3-mini",
            maxTokens: 1024
        )
        let client = OpenAILLMClient(http: http)
        let translated = try await client.translateChineseToEnglish("水手领", profile: profile, apiKey: "sk-test")

        #expect(translated == "sailor collar")
        let attempts = capturedBodies.withLock { $0 }
        #expect(attempts.count == 2)
        #expect(attempts[0].maxTokens == 1024)
        #expect(attempts[1].maxTokens == nil)
        #expect(attempts[1].maxCompletionTokens == 1024)
        #expect(attempts[1].temperature == nil)
    }

    @Test("LLM 连接测试不传 temperature、预算充足且允许推理模型返回空正文但 choices 非空")
    func testConnectionAcceptsReasoningModelEmptyContentChoice() async throws {
        let capturedBody = Mutex<CapturedChatRequest?>(nil)
        let http = LLMStubHTTPClient { request in
            let url = try #require(request.url)
            let bodyData = try #require(request.httpBody)
            let parsedRequest = try CapturedChatRequest.decode(from: bodyData)
            capturedBody.withLock { $0 = parsedRequest }

            let ok = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            let payload = """
                {
                  "choices": [
                    {
                      "finish_reason": "length",
                      "message": {
                        "reasoning_content": "ping acknowledged",
                        "content": ""
                      }
                    }
                  ]
                }
                """
            return (Data(payload.utf8), ok)
        }

        let profile = LLMProfile(
            name: "Reasoning",
            baseURLString: "https://api.example.com/v1",
            modelID: "deepseek-reasoner"
        )
        let client = OpenAILLMClient(http: http)
        let latency = try await client.testConnection(profile: profile, apiKey: "sk-test")

        #expect(latency > 0)
        let body = try #require(capturedBody.withLock { $0 })
        #expect((body.maxTokens ?? 0) >= 64)
        #expect(body.temperature == nil)
    }

    @Test("LLM 容错模型列表与错误码映射准确区分鉴权失败、限流与无效响应")
    func resilientModelsFetchAndErrorMapping() async throws {
        let modelsHTTP = LLMStubHTTPClient { request in
            let url = try #require(request.url)
            let ok = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            let payload = #"{"data":[{"id":"qwen3-max"},{"id":"deepseek-r1"},{"id":"qwen3-max"}]}"#
            return (Data(payload.utf8), ok)
        }

        let profile = LLMProfile(
            name: "Proxy",
            baseURLString: "https://proxy.example.com/v1",
            modelID: "qwen3-max"
        )
        let models = try await OpenAILLMClient(http: modelsHTTP).fetchModels(profile: profile, apiKey: "sk-test")
        #expect(models == ["deepseek-r1", "qwen3-max"])

        let unauthorizedHTTP = LLMStubHTTPClient { request in
            let url = try #require(request.url)
            let res = try #require(
                HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil)
            )
            return (Data(#"{"error":{"code":"invalid_api_key"}}"#.utf8), res)
        }
        await #expect(throws: LLMError.unauthorized) {
            _ = try await OpenAILLMClient(http: unauthorizedHTTP)
                .translateChineseToEnglish("银发", profile: profile, apiKey: "sk-bad")
        }

        let rateLimitedHTTP = LLMStubHTTPClient { request in
            let url = try #require(request.url)
            let res = try #require(
                HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: nil)
            )
            return (Data(), res)
        }
        await #expect(throws: LLMError.rateLimited) {
            _ = try await OpenAILLMClient(http: rateLimitedHTTP)
                .translateChineseToEnglish("银发", profile: profile, apiKey: "sk-test")
        }

        let emptyChoicesHTTP = LLMStubHTTPClient { request in
            let url = try #require(request.url)
            let res = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (Data(#"{"choices":[]}"#.utf8), res)
        }
        await #expect(throws: LLMError.invalidResponse) {
            _ = try await OpenAILLMClient(http: emptyChoicesHTTP)
                .translateChineseToEnglish("银发", profile: profile, apiKey: "sk-test")
        }
    }

    @Test("OpenAILLMClient 显式系统指令与临时自定义指令支持空/非空提示词并校验必填项")
    func explicitSystemPromptAndCustomInstruction() async throws {
        let profile = LLMProfile(
            name: "Proxy",
            baseURLString: "https://proxy.example.com/v1",
            modelID: "gpt-4o-mini",
            customSystemPrompt: "Legacy prompt should be ignored by explicit API"
        )
        let capturedMessages = Mutex<[[CapturedChatMessage]]>([])
        let http = LLMStubHTTPClient { request in
            let url = try #require(request.url)
            let body = try #require(request.httpBody)
            let decoded = try CapturedChatRequest.decode(from: body)
            capturedMessages.withLock { $0.append(decoded.messages ?? []) }
            let ok = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            let json =
                #"{"choices":[{"message":{"content":"<think>reasoning</think>\n```text\n1girl, rainy night, neon lights\n```"},"finish_reason":"stop"}]}"#
            return (Data(json.utf8), ok)
        }

        let client = OpenAILLMClient(http: http)

        let presetResult = try await client.transformPrompt(
            "1girl, daylight",
            systemPrompt: "Custom painterly system instruction.",
            profile: profile,
            apiKey: "sk-test"
        )
        #expect(presetResult == "1girl, rainy night, neon lights")

        let modifiedResult = try await client.transformPromptWithCustomInstruction(
            "1girl, sunny sky",
            instruction: "把背景改成雨夜霓虹",
            isNegative: false,
            profile: profile,
            apiKey: "sk-test"
        )
        #expect(modifiedResult == "1girl, rainy night, neon lights")

        let generatedFromEmpty = try await client.transformPromptWithCustomInstruction(
            "   ",
            instruction: "画一个雨夜打伞的银发少女",
            isNegative: true,
            profile: profile,
            apiKey: "sk-test"
        )
        #expect(generatedFromEmpty == "1girl, rainy night, neon lights")

        await #expect(throws: LLMError.emptyPrompt) {
            _ = try await client.transformPrompt(
                "   ",
                systemPrompt: "Custom painterly system instruction.",
                profile: profile,
                apiKey: "sk-test"
            )
        }

        await #expect(throws: LLMError.emptySystemPrompt) {
            _ = try await client.transformPrompt(
                "1girl",
                systemPrompt: "  \n ",
                profile: profile,
                apiKey: "sk-test"
            )
        }

        await #expect(throws: LLMError.emptyInstruction) {
            _ = try await client.transformPromptWithCustomInstruction(
                "1girl",
                instruction: "  ",
                isNegative: false,
                profile: profile,
                apiKey: "sk-test"
            )
        }

        let sent = capturedMessages.withLock { $0 }
        #expect(sent.count == 3)
        #expect(sent[0].first?.content == "Custom painterly system instruction.")
        #expect(sent[0].last?.content == "1girl, daylight")

        #expect(sent[1].first?.content.contains("positive") == true)
        #expect(sent[1].last?.content.contains("Current prompt:\n1girl, sunny sky") == true)
        #expect(sent[1].last?.content.contains("Instruction:\n把背景改成雨夜霓虹") == true)

        #expect(sent[2].first?.content.contains("negative") == true)
        #expect(sent[2].last?.content == "Instruction:\n画一个雨夜打伞的银发少女")
    }

    @Test("LLMImageInput 精确嗅探 PNG/JPEG/WebP 魔数并拦截空数据")
    func imageInputMIMETypeDetectionAndValidation() throws {
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let jpegBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        let webpBytes = Data([0x52, 0x49, 0x46, 0x46, 0x12, 0x00, 0x00, 0x00, 0x57, 0x45, 0x42, 0x50])
        let unknownBytes = Data([0x01, 0x02, 0x03])

        let pngInput = try LLMImageInput.validated(data: pngBytes)
        #expect(pngInput.mimeType == "image/png")
        #expect(pngInput.dataURLString.hasPrefix("data:image/png;base64,"))

        let jpegInput = try LLMImageInput.validated(data: jpegBytes, detail: .high)
        #expect(jpegInput.mimeType == "image/jpeg")
        #expect(jpegInput.detail == .high)
        #expect(jpegInput.dataURLString.hasPrefix("data:image/jpeg;base64,"))

        let webpInput = try LLMImageInput.validated(data: webpBytes)
        #expect(webpInput.mimeType == "image/webp")
        #expect(webpInput.dataURLString.hasPrefix("data:image/webp;base64,"))

        let fallbackInput = try LLMImageInput.validated(data: unknownBytes)
        #expect(fallbackInput.mimeType == "image/jpeg")

        // 非法显式 MIME（空子类型或含分号/空白）自动回退魔数嗅探
        let malformedEmptySubtype = try LLMImageInput.validated(data: pngBytes, mimeType: "image/")
        #expect(malformedEmptySubtype.mimeType == "image/png")
        let malformedInjection = try LLMImageInput.validated(data: webpBytes, mimeType: "image/png; charset=utf-8")
        #expect(malformedInjection.mimeType == "image/webp")

        #expect(throws: LLMError.emptyImageData) {
            _ = try LLMImageInput.validated(data: Data())
        }
    }

    @Test("OpenAILLMClient.reversePrompt 构造标准多模态 image_url 载荷、扩容 token 预算并识别不支持视觉的纯文本模型")
    func multimodalReversePromptPayloadAndVisionNotSupported() async throws {
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0xAA, 0xBB])
        let imageInput = try LLMImageInput.validated(data: pngBytes, detail: .auto)
        let profile = LLMProfile(
            name: "Vision",
            baseURLString: "https://vision.example.com/v1",
            modelID: "gpt-4o-mini",
            maxTokens: 512
        )

        let capturedBody = Mutex<Data?>(nil)
        let okHTTP = LLMStubHTTPClient { request in
            capturedBody.withLock { $0 = request.httpBody }
            let url = try #require(request.url)
            let ok = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            let json =
                #"{"choices":[{"message":{"content":"<think>check image</think>\n1girl, silver hair, serafuku, smile"},"finish_reason":"stop"}]}"#
            return (Data(json.utf8), ok)
        }

        let tags = try await OpenAILLMClient(http: okHTTP).reversePrompt(
            from: imageInput,
            systemPrompt: AIPromptScenario.img2Prompt.defaultSystemPrompt(),
            profile: profile,
            apiKey: "sk-vision"
        )
        #expect(tags == "1girl, silver hair, serafuku, smile")

        let rawBody = try #require(capturedBody.withLock { $0 })
        let jsonObject = try #require(try JSONSerialization.jsonObject(with: rawBody) as? [String: Any])
        #expect((jsonObject["max_tokens"] as? Int) == 768)
        let messages = try #require(jsonObject["messages"] as? [[String: Any]])
        #expect(messages.count == 2)
        let userParts = try #require(messages[1]["content"] as? [[String: Any]])
        #expect(userParts.count == 2)
        #expect((userParts[0]["type"] as? String) == "text")
        #expect((userParts[1]["type"] as? String) == "image_url")
        let imageURLDict = try #require(userParts[1]["image_url"] as? [String: Any])
        #expect((imageURLDict["url"] as? String) == imageInput.dataURLString)
        #expect((imageURLDict["detail"] as? String) == "auto")

        // 纯文本模型返回不支持 image_url 的 400 错误时直接映射为 .visionNotSupported，不触发无意义重试
        let requestCount = Mutex<Int>(0)
        let textOnlyHTTP = LLMStubHTTPClient { request in
            requestCount.withLock { $0 += 1 }
            let url = try #require(request.url)
            let res = try #require(
                HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: nil)
            )
            let payload =
                #"{"error":{"message":"Failed to deserialize the JSON body: unknown variant `image_url`, expected `text`","type":"invalid_request_error"}}"#
            return (Data(payload.utf8), res)
        }

        await #expect(throws: LLMError.visionNotSupported) {
            _ = try await OpenAILLMClient(http: textOnlyHTTP).reversePrompt(
                from: imageInput,
                systemPrompt: AIPromptScenario.img2Prompt.defaultSystemPrompt(),
                profile: profile,
                apiKey: "sk-text-only"
            )
        }
        #expect(requestCount.withLock { $0 } == 1)

        await #expect(throws: LLMError.emptySystemPrompt) {
            _ = try await OpenAILLMClient(http: okHTTP).reversePrompt(
                from: imageInput,
                systemPrompt: "  ",
                profile: profile,
                apiKey: "sk-vision"
            )
        }

        // HTTP 200 内嵌 error 字典与主流纯文本模型报错文案均映射为 .visionNotSupported
        let embeddedVisionErrorHTTP = LLMStubHTTPClient { request in
            let url = try #require(request.url)
            let ok = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            let payload =
                #"{"error":{"message":"Model deepseek-chat does not support vision","type":"invalid_request_error"}}"#
            return (Data(payload.utf8), ok)
        }
        await #expect(throws: LLMError.visionNotSupported) {
            _ = try await OpenAILLMClient(http: embeddedVisionErrorHTTP).reversePrompt(
                from: imageInput,
                systemPrompt: AIPromptScenario.img2Prompt.defaultSystemPrompt(),
                profile: profile,
                apiKey: "sk-embedded"
            )
        }

        // 多模态请求：非视觉 400 自动切换 max_completion_tokens 降级，并在推理耗尽预算时扩容至 1536
        let observedMaxTokens = Mutex<[Int]>([])
        let observedTokenFields = Mutex<[String]>([])
        let expandHTTP = LLMStubHTTPClient { request in
            let url = try #require(request.url)
            if let body = request.httpBody,
                let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
            {
                if let maxTokens = obj["max_tokens"] as? Int {
                    observedMaxTokens.withLock { $0.append(maxTokens) }
                    observedTokenFields.withLock { $0.append("max_tokens") }
                } else if let maxCompletion = obj["max_completion_tokens"] as? Int {
                    observedMaxTokens.withLock { $0.append(maxCompletion) }
                    observedTokenFields.withLock { $0.append("max_completion_tokens") }
                }
            }
            let callIndex = observedMaxTokens.withLock { $0.count }
            if callIndex == 1 {
                let bad = try #require(
                    HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: nil)
                )
                return (
                    Data(#"{"error":{"message":"Unsupported parameter: max_tokens"}}"#.utf8),
                    bad
                )
            }
            let ok = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            if callIndex == 2 {
                let truncated =
                    #"{"choices":[{"message":{"content":"","reasoning_content":"analyzing details..."},"finish_reason":"length"}]}"#
                return (Data(truncated.utf8), ok)
            }
            let finalJSON =
                #"{"choices":[{"message":{"content":"1. 1girl\n2. silver hair, serafuku"},"finish_reason":"stop"}]}"#
            return (Data(finalJSON.utf8), ok)
        }

        let expandedTags = try await OpenAILLMClient(http: expandHTTP).reversePrompt(
            from: imageInput,
            systemPrompt: AIPromptScenario.img2Prompt.defaultSystemPrompt(),
            profile: profile,
            apiKey: "sk-expand"
        )
        #expect(expandedTags == "1girl, silver hair, serafuku")
        #expect(
            observedTokenFields.withLock { $0 } == ["max_tokens", "max_completion_tokens", "max_completion_tokens"])
        #expect(observedMaxTokens.withLock { $0 } == [768, 768, 1_536])
    }
}

private struct CapturedChatMessage: Decodable, Sendable {
    let role: String
    let content: String
}

private struct CapturedChatRequest: Decodable, Sendable {
    let messages: [CapturedChatMessage]?
    let maxTokens: Int?
    let maxCompletionTokens: Int?
    let temperature: Double?

    enum CodingKeys: String, CodingKey {
        case messages
        case maxTokens = "max_tokens"
        case maxCompletionTokens = "max_completion_tokens"
        case temperature
    }

    static func decode(from data: Data) throws -> CapturedChatRequest {
        try JSONDecoder().decode(CapturedChatRequest.self, from: data)
    }
}

private struct LLMStubHTTPClient: HTTPClient {
    let handler: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await handler(request)
    }
}
