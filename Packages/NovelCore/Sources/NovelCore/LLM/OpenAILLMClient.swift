import Foundation
import OpenAI

/// 基于 `MacPaw/OpenAI` 的 `LLMService` 生产实现，隔离第三方 SDK 类型，
/// 并在第三方兼容代理出现参数差异、非标准 JSON 字段或推理模型输出为空时自动降级到容错解析通道。
public struct OpenAILLMClient: LLMService, Sendable {
    internal static let minimumTranslationMaxTokens = 512
    internal static let minimumVisionMaxTokens = 768
    private static let connectionTestMaxTokens = 64
    private static let expandedReasoningMaxTokensCap = 2048
    internal static let defaultVisionUserPrompt = "Analyze this image and output the prompt tags."

    internal enum ChatMessageContent: Sendable {
        case text(String)
        case multimodal(text: String, imageDataURL: String, detail: LLMImageInput.Detail)
    }

    internal struct ChatMessagePayload: Sendable {
        let role: String
        let content: ChatMessageContent

        init(role: String, content: String) {
            self.role = role
            self.content = .text(content)
        }

        init(role: String, multimodalText: String, image: LLMImageInput) {
            self.role = role
            self.content = .multimodal(
                text: multimodalText,
                imageDataURL: image.dataURLString,
                detail: image.detail
            )
        }

        var containsImage: Bool {
            if case .multimodal = content {
                return true
            }
            return false
        }
    }

    private enum TokenLimitField: String, Sendable {
        case maxTokens = "max_tokens"
        case maxCompletionTokens = "max_completion_tokens"
    }

    internal struct ParsedChatPayload: Equatable, Sendable {
        let hasChoices: Bool
        let content: String?
        let finishReason: String?
        let hasReasoning: Bool
    }

    private let timeoutInterval: TimeInterval
    private let sdkSession: URLSession
    private let fallbackHTTP: (any HTTPClient)?
    private let skipSDKPrimary: Bool

    public init(timeoutInterval: TimeInterval = 45) {
        self.timeoutInterval = timeoutInterval
        let session = URLSessionHTTPClient.makeHardenedSession(
            timeoutIntervalForRequest: timeoutInterval,
            timeoutIntervalForResource: max(timeoutInterval * 2, 60)
        )
        self.sdkSession = session
        self.fallbackHTTP = URLSessionHTTPClient(session: session)
        self.skipSDKPrimary = false
    }

    /// 供核心层单测注入自定义 `HTTPClient` 桩，验证第三方代理兼容解析、参数回退与推理模型预算逻辑。
    internal init(
        timeoutInterval: TimeInterval = 45,
        http: any HTTPClient,
        skipSDKPrimary: Bool = true
    ) {
        self.timeoutInterval = timeoutInterval
        self.sdkSession = URLSessionHTTPClient.makeHardenedSession(
            timeoutIntervalForRequest: timeoutInterval,
            timeoutIntervalForResource: max(timeoutInterval * 2, 60)
        )
        self.fallbackHTTP = http
        self.skipSDKPrimary = skipSDKPrimary
    }

    public func fetchModels(profile: LLMProfile, apiKey: String) async throws(LLMError) -> [String] {
        let trimmedKey = try validatedAPIKey(apiKey)
        let endpoint = try profile.endpointComponents()

        if !skipSDKPrimary {
            let client = makeClient(endpoint: endpoint, apiKey: trimmedKey)
            do {
                let result = try await client.models()
                let sorted = Self.normalizeModelIDs(result.data.map(\.id))
                Log.network.debug("LLM 模型列表拉取成功，数量: \(sorted.count, privacy: .public)")
                return sorted
            } catch {
                if !shouldFallbackAfterSDKError(error) {
                    throw mapError(error)
                }
                logSDKFallbackReason(error, operation: "models")
            }
        }

        return try await fetchModelsViaHTTP(endpoint: endpoint, apiKey: trimmedKey)
    }

    public func testConnection(profile: LLMProfile, apiKey: String) async throws(LLMError) -> TimeInterval {
        let trimmedKey = try validatedAPIKey(apiKey)
        let endpoint = try profile.endpointComponents()
        let clock = ContinuousClock()
        let started = clock.now
        let trimmedModel = profile.modelID.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmedModel.isEmpty {
            _ = try await fetchModels(profile: profile, apiKey: trimmedKey)
        } else {
            _ = try await executeChatCompletion(
                messages: [ChatMessagePayload(role: "user", content: "ping")],
                model: trimmedModel,
                maxTokens: Self.connectionTestMaxTokens,
                temperature: nil,
                requireTextContent: false,
                endpoint: endpoint,
                apiKey: trimmedKey
            )
        }

        let elapsed = started.duration(to: clock.now)
        let seconds =
            Double(elapsed.components.seconds)
            + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000_000.0
        Log.network.debug("LLM 连接测试成功，耗时 \(Int(seconds * 1000), privacy: .public) ms")
        return max(seconds, 0.001)
    }

    internal func executeChatCompletion(
        messages: [ChatMessagePayload],
        model: String,
        maxTokens: Int,
        temperature: Double?,
        requireTextContent: Bool,
        endpoint: LLMProfile.EndpointComponents,
        apiKey: String
    ) async throws(LLMError) -> String {
        var fallbackMaxTokens = maxTokens

        let containsImage = messages.contains(where: \.containsImage)

        if !skipSDKPrimary {
            let client = makeClient(endpoint: endpoint, apiKey: apiKey)
            let query = makeSDKChatQuery(
                messages: messages,
                model: model,
                maxTokens: maxTokens,
                temperature: temperature
            )
            do {
                let result = try await client.chats(query: query)
                if !requireTextContent {
                    if !result.choices.isEmpty {
                        return ""
                    }
                    Log.network.notice("LLM SDK 返回空 choices，切换兼容请求重试")
                } else if let usableContent = extractUsableSDKContent(from: result) {
                    return usableContent
                } else {
                    let hitLengthLimit = result.choices.contains { $0.finishReason == "length" }
                    let hasReasoning = result.choices.contains {
                        !($0.message.reasoning?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                    }
                    if hitLengthLimit || hasReasoning {
                        fallbackMaxTokens = min(max(maxTokens * 2, 1024), Self.expandedReasoningMaxTokensCap)
                    }
                    Log.network.notice(
                        "LLM SDK 返回空有效内容（choices=\(result.choices.count, privacy: .public), lengthLimit=\(hitLengthLimit, privacy: .public), hasReasoning=\(hasReasoning, privacy: .public)），切换兼容请求重试"
                    )
                }
            } catch {
                if !shouldFallbackAfterSDKError(error, containsImage: containsImage) {
                    throw mapError(error, containsImage: containsImage)
                }
                logSDKFallbackReason(error, operation: "chat")
            }
        }

        return try await executeChatCompletionViaHTTP(
            messages: messages,
            model: model,
            maxTokens: fallbackMaxTokens,
            temperature: temperature,
            requireTextContent: requireTextContent,
            containsImage: containsImage,
            endpoint: endpoint,
            apiKey: apiKey
        )
    }

    private func executeChatCompletionViaHTTP(
        messages: [ChatMessagePayload],
        model: String,
        maxTokens: Int,
        temperature: Double?,
        requireTextContent: Bool,
        containsImage: Bool,
        endpoint: LLMProfile.EndpointComponents,
        apiKey: String
    ) async throws(LLMError) -> String {
        let http = resolvedHTTPClient()
        let url = try makeEndpointURL(endpoint: endpoint, suffix: "/chat/completions")

        var activeTokenField: TokenLimitField = .maxTokens
        var activeTemperature = temperature
        var activeMaxTokens = maxTokens

        var (data, response) = try await sendChatHTTPRequest(
            http: http,
            url: url,
            apiKey: apiKey,
            messages: messages,
            model: model,
            tokenField: activeTokenField,
            maxTokens: activeMaxTokens,
            temperature: activeTemperature
        )

        if (response.statusCode == 400 || response.statusCode == 422)
            && !(containsImage && Self.isVisionUnsupportedResponse(data: data))
        {
            Log.network.notice(
                "LLM 兼容请求返回 \(response.statusCode, privacy: .public)，改用 max_completion_tokens 重试"
            )
            activeTokenField = .maxCompletionTokens
            activeTemperature = nil
            (data, response) = try await sendChatHTTPRequest(
                http: http,
                url: url,
                apiKey: apiKey,
                messages: messages,
                model: model,
                tokenField: activeTokenField,
                maxTokens: activeMaxTokens,
                temperature: activeTemperature
            )
        }

        try validateHTTPStatus(response.statusCode, data: data, containsImage: containsImage)
        var parsed = try Self.parseChatCompletionPayload(from: data, containsImage: containsImage)

        if !requireTextContent {
            guard parsed.hasChoices else {
                Log.network.notice("LLM 连接探测响应缺少 choices")
                throw .invalidResponse
            }
            return ""
        }

        if let content = parsed.content, Self.hasUsableContent(content) {
            return content
        }

        let shouldExpandBudget =
            (parsed.hasReasoning || parsed.finishReason == "length")
            && activeMaxTokens < Self.expandedReasoningMaxTokensCap
        if shouldExpandBudget {
            activeMaxTokens = min(max(activeMaxTokens * 2, 1024), Self.expandedReasoningMaxTokensCap)
            Log.network.notice(
                "LLM 推理阶段耗尽 token 预算，自动扩容至 \(activeMaxTokens, privacy: .public) 重试"
            )
            (data, response) = try await sendChatHTTPRequest(
                http: http,
                url: url,
                apiKey: apiKey,
                messages: messages,
                model: model,
                tokenField: activeTokenField,
                maxTokens: activeMaxTokens,
                temperature: activeTemperature
            )
            try validateHTTPStatus(response.statusCode, data: data, containsImage: containsImage)
            parsed = try Self.parseChatCompletionPayload(from: data, containsImage: containsImage)
            if let content = parsed.content, Self.hasUsableContent(content) {
                return content
            }
        }

        Log.network.notice(
            "LLM 兼容响应无可用正文（hasChoices=\(parsed.hasChoices, privacy: .public), finishReason=\(parsed.finishReason ?? "nil", privacy: .public), hasReasoning=\(parsed.hasReasoning, privacy: .public)）"
        )
        throw .invalidResponse
    }

    private func fetchModelsViaHTTP(
        endpoint: LLMProfile.EndpointComponents,
        apiKey: String
    ) async throws(LLMError) -> [String] {
        let http = resolvedHTTPClient()
        let url = try makeEndpointURL(endpoint: endpoint, suffix: "/models")

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeoutInterval
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await http.data(for: request)
        } catch {
            throw mapError(error)
        }

        try validateHTTPStatus(response.statusCode, data: data)
        let sorted = try Self.extractModelIDs(from: data)
        Log.network.debug("LLM 兼容模型列表拉取成功，数量: \(sorted.count, privacy: .public)")
        return sorted
    }

    private func sendChatHTTPRequest(
        http: any HTTPClient,
        url: URL,
        apiKey: String,
        messages: [ChatMessagePayload],
        model: String,
        tokenField: TokenLimitField,
        maxTokens: Int,
        temperature: Double?
    ) async throws(LLMError) -> (Data, HTTPURLResponse) {
        let serializedMessages: [[String: Any]] = messages.map { message in
            switch message.content {
            case .text(let text):
                return ["role": message.role, "content": text]
            case .multimodal(let text, let imageDataURL, let detail):
                let parts: [[String: Any]] = [
                    ["type": "text", "text": text],
                    [
                        "type": "image_url",
                        "image_url": [
                            "url": imageDataURL,
                            "detail": detail.rawValue,
                        ],
                    ],
                ]
                return ["role": message.role, "content": parts]
            }
        }
        var payload: [String: Any] = [
            "model": model,
            "messages": serializedMessages,
            "stream": false,
            tokenField.rawValue: maxTokens,
        ]
        if let temperature {
            payload["temperature"] = temperature
        }

        let bodyData: Data
        do {
            bodyData = try JSONSerialization.data(withJSONObject: payload)
        } catch {
            throw .invalidResponse
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeoutInterval
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = bodyData

        do {
            return try await http.data(for: request)
        } catch {
            throw mapError(error)
        }
    }

    private func validateHTTPStatus(
        _ statusCode: Int,
        data: Data,
        containsImage: Bool = false
    ) throws(LLMError) {
        guard !(200..<300).contains(statusCode) else { return }
        Log.network.notice("LLM 兼容请求返回非 2xx 状态码: \(statusCode, privacy: .public)")
        if statusCode == 401 || statusCode == 403 {
            throw .unauthorized
        }
        if statusCode == 429 {
            throw .rateLimited
        }
        if containsImage && (statusCode == 400 || statusCode == 422 || statusCode == 404)
            && Self.isVisionUnsupportedResponse(data: data)
        {
            throw .visionNotSupported
        }
        if let jsonObject = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let errorDict = jsonObject["error"] as? [String: Any]
        {
            let mapped = Self.mapEmbeddedErrorDictionary(errorDict, containsImage: containsImage)
            if mapped == .unauthorized || mapped == .rateLimited || mapped == .visionNotSupported {
                throw mapped
            }
        }
        throw .requestFailed(statusCode: statusCode)
    }

    private func makeSDKChatQuery(
        messages: [ChatMessagePayload],
        model: String,
        maxTokens: Int,
        temperature: Double?
    ) -> ChatQuery {
        let sdkMessages: [ChatQuery.ChatCompletionMessageParam] = messages.map { message in
            switch message.content {
            case .text(let text):
                if message.role == "system" {
                    return .system(.init(content: .textContent(text)))
                }
                return .user(.init(content: .string(text)))
            case .multimodal(let text, let imageDataURL, let detail):
                let sdkDetail: ChatQuery.ChatCompletionMessageParam.ContentPartImageParam.ImageURL.Detail =
                    switch detail {
                    case .auto: .auto
                    case .low: .low
                    case .high: .high
                    }
                return .user(
                    .init(
                        content: .contentParts([
                            .text(.init(text: text)),
                            .image(.init(imageUrl: .init(url: imageDataURL, detail: sdkDetail))),
                        ])
                    )
                )
            }
        }
        return ChatQuery(
            messages: sdkMessages,
            model: model,
            maxCompletionTokens: maxTokens,
            temperature: temperature
        )
    }

    private func extractUsableSDKContent(from result: ChatResult) -> String? {
        for choice in result.choices {
            if let content = choice.message.content, Self.hasUsableContent(content) {
                return content
            }
        }
        return nil
    }

    internal func validatedAPIKey(_ apiKey: String) throws(LLMError) -> String {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw .missingAPIKey
        }
        return trimmed
    }

    private func makeClient(endpoint: LLMProfile.EndpointComponents, apiKey: String) -> OpenAI {
        let configuration = OpenAI.Configuration(
            token: apiKey,
            host: endpoint.host,
            port: endpoint.port,
            scheme: endpoint.scheme,
            basePath: endpoint.basePath,
            timeoutInterval: timeoutInterval,
            parsingOptions: [.fillRequiredFieldIfKeyNotFound, .fillRequiredFieldIfValueNotFound]
        )
        return OpenAI(configuration: configuration, session: sdkSession)
    }

    private func resolvedHTTPClient() -> any HTTPClient {
        if let fallbackHTTP {
            return fallbackHTTP
        }
        return URLSessionHTTPClient()
    }

    private func makeEndpointURL(
        endpoint: LLMProfile.EndpointComponents,
        suffix: String
    ) throws(LLMError) -> URL {
        var components = URLComponents()
        components.scheme = endpoint.scheme
        components.host = endpoint.host
        components.port = endpoint.port == 443 ? nil : endpoint.port
        let normalizedBase =
            endpoint.basePath.hasSuffix("/")
            ? String(endpoint.basePath.dropLast())
            : endpoint.basePath
        components.path = "\(normalizedBase)\(suffix)"
        guard let url = components.url else {
            throw .invalidBaseURL
        }
        return url
    }

    private func shouldFallbackAfterSDKError(_ error: any Error, containsImage: Bool = false) -> Bool {
        if error is CancellationError {
            return false
        }
        if let urlError = error as? URLError, urlError.code == .cancelled {
            return false
        }
        if error is DecodingError {
            return true
        }
        if let openAIError = error as? OpenAIError {
            switch openAIError {
            case .emptyData:
                return true
            case .statusError(_, let statusCode):
                return statusCode == 400 || statusCode == 422
            }
        }
        if let apiError = error as? APIErrorResponse {
            let code = apiError.error.code?.lowercased() ?? ""
            let type = apiError.error.type.lowercased()
            if code.contains("invalid_api_key") || type.contains("authentication")
                || code.contains("rate_limit") || type.contains("rate_limit")
            {
                return false
            }
            if containsImage && Self.isVisionUnsupportedMessage(apiError.error.message) {
                return false
            }
            return true
        }
        return false
    }

    private func logSDKFallbackReason(_ error: any Error, operation: String) {
        if let decodingError = error as? DecodingError {
            let detail = Self.describeDecodingError(decodingError)
            Log.network.notice(
                "LLM SDK \(operation, privacy: .public) 解码失败（\(detail, privacy: .public)），切换兼容通道"
            )
            return
        }
        if let openAIError = error as? OpenAIError {
            switch openAIError {
            case .emptyData:
                Log.network.notice("LLM SDK \(operation, privacy: .public) 返回空数据，切换兼容通道")
            case .statusError(_, let statusCode):
                Log.network.notice(
                    "LLM SDK \(operation, privacy: .public) 返回状态码 \(statusCode, privacy: .public)，切换兼容通道"
                )
            }
            return
        }
        if let apiError = error as? APIErrorResponse {
            Log.network.notice(
                "LLM SDK \(operation, privacy: .public) 返回 APIErrorResponse（type=\(apiError.error.type, privacy: .public)），切换兼容通道"
            )
            return
        }
        Log.network.notice(
            "LLM SDK \(operation, privacy: .public) 异常（\(String(describing: type(of: error)), privacy: .public)），切换兼容通道"
        )
    }

    private func mapError(_ error: any Error, containsImage: Bool = false) -> LLMError {
        if let llmError = error as? LLMError {
            return llmError
        }
        if error is CancellationError {
            return .cancelled
        }
        if let urlError = error as? URLError, urlError.code == .cancelled {
            return .cancelled
        }
        if let openAIError = error as? OpenAIError {
            switch openAIError {
            case .emptyData:
                return .invalidResponse
            case .statusError(_, let statusCode):
                Log.network.notice("LLM 请求返回非 2xx 状态码: \(statusCode, privacy: .public)")
                return Self.error(forStatusCode: statusCode)
            }
        }
        if let apiError = error as? APIErrorResponse {
            let code = apiError.error.code?.lowercased() ?? ""
            let type = apiError.error.type.lowercased()
            Log.network.notice("LLM API 返回错误类型: \(type, privacy: .public)")
            if code.contains("invalid_api_key") || type.contains("authentication") {
                return .unauthorized
            }
            if code.contains("rate_limit") || type.contains("rate_limit") {
                return .rateLimited
            }
            if containsImage && Self.isVisionUnsupportedMessage(apiError.error.message) {
                return .visionNotSupported
            }
            return .requestFailed(statusCode: nil)
        }
        if let decodingError = error as? DecodingError {
            let detail = Self.describeDecodingError(decodingError)
            Log.network.notice("LLM 响应解码失败: \(detail, privacy: .public)")
            return .invalidResponse
        }
        Log.network.notice("LLM 请求失败: \(String(describing: type(of: error)), privacy: .public)")
        return .requestFailed(statusCode: nil)
    }

    private static func error(forStatusCode statusCode: Int) -> LLMError {
        switch statusCode {
        case 401, 403:
            return .unauthorized
        case 429:
            return .rateLimited
        default:
            return .requestFailed(statusCode: statusCode)
        }
    }

    private static func describeDecodingError(_ error: DecodingError) -> String {
        switch error {
        case .keyNotFound(let key, let context):
            let path = (context.codingPath + [key]).map(\.stringValue).joined(separator: ".")
            return "keyNotFound(\(path))"
        case .valueNotFound(let type, let context):
            let path = context.codingPath.map(\.stringValue).joined(separator: ".")
            return "valueNotFound(\(type)@\(path))"
        case .typeMismatch(let type, let context):
            let path = context.codingPath.map(\.stringValue).joined(separator: ".")
            return "typeMismatch(\(type)@\(path))"
        case .dataCorrupted(let context):
            let path = context.codingPath.map(\.stringValue).joined(separator: ".")
            return "dataCorrupted(\(path))"
        @unknown default:
            return "unknown"
        }
    }
}
