import Foundation

/// OpenAI 兼容大语言模型服务端配置（不含 API Key；密钥统一经 `CredentialStore` 存于钥匙串）。
public struct LLMProfile: Identifiable, Codable, Hashable, Sendable {
    /// 拆分后的网关连接要素，供 `OpenAILLMClient` 构造客户端配置。
    public struct EndpointComponents: Equatable, Sendable {
        public let scheme: String
        public let host: String
        public let port: Int
        public let basePath: String

        public init(scheme: String, host: String, port: Int, basePath: String) {
            self.scheme = scheme
            self.host = host
            self.port = port
            self.basePath = basePath
        }
    }

    public static let defaultTemperature: Double = 0.7
    public static let defaultMaxTokens: Int = 512
    public static let temperatureRange: ClosedRange<Double> = 0.0...1.5
    public static let maxTokensRange: ClosedRange<Int> = 256...2048

    public var id: UUID
    public var name: String
    public var baseURLString: String
    public var modelID: String
    public var temperature: Double
    public var maxTokens: Int
    public var customSystemPrompt: String

    public init(
        id: UUID = UUID(),
        name: String,
        baseURLString: String,
        modelID: String,
        temperature: Double = LLMProfile.defaultTemperature,
        maxTokens: Int = LLMProfile.defaultMaxTokens,
        customSystemPrompt: String = ""
    ) {
        self.id = id
        self.name = name
        self.baseURLString = baseURLString
        self.modelID = modelID
        self.temperature = Self.clampTemperature(temperature)
        self.maxTokens = Self.clampMaxTokens(maxTokens)
        self.customSystemPrompt = customSystemPrompt
    }

    /// 校验并规范化用户填写的 AI 模型配置。
    ///
    /// 仅接受 HTTPS 端点，拒绝网页 HTML、query 与 fragment，并自动去除误填的 `/chat/completions` 或 `/models` 尾路径。
    public static func validated(
        id: UUID = UUID(),
        name: String,
        baseURLString: String,
        modelID: String,
        temperature: Double = LLMProfile.defaultTemperature,
        maxTokens: Int = LLMProfile.defaultMaxTokens,
        customSystemPrompt: String = "",
        requireModelID: Bool = true
    ) throws(LLMError) -> LLMProfile {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { throw .emptyName }

        let parsed = try parseEndpoint(from: baseURLString)
        let normalizedURLString = formatNormalizedBaseURL(from: parsed)

        let trimmedModel = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        if requireModelID && trimmedModel.isEmpty {
            throw .missingModel
        }

        return LLMProfile(
            id: id,
            name: trimmedName,
            baseURLString: normalizedURLString,
            modelID: trimmedModel,
            temperature: clampTemperature(temperature),
            maxTokens: clampMaxTokens(maxTokens),
            customSystemPrompt: customSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    /// 解析当前配置的 `scheme` / `host` / `port` / `basePath`（默认 `/v1`）。
    public func endpointComponents() throws(LLMError) -> EndpointComponents {
        try Self.parseEndpoint(from: baseURLString)
    }

    /// 解析任意 OpenAI 兼容网关地址，严格要求 HTTPS。
    public static func parseEndpoint(from rawURLString: String) throws(LLMError) -> EndpointComponents {
        var text = rawURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") {
            text.removeLast()
        }

        guard let components = URLComponents(string: text),
            let scheme = components.scheme?.lowercased(),
            let host = components.host, !host.isEmpty
        else {
            throw .invalidBaseURL
        }
        guard scheme == "https" else {
            throw .insecureScheme
        }
        guard components.user == nil, components.password == nil else {
            throw .invalidBaseURL
        }
        guard components.query == nil, components.fragment == nil else {
            throw .invalidBaseURL
        }

        let lowerPath = components.path.lowercased()
        if lowerPath.hasSuffix(".html") || lowerPath.hasSuffix(".htm") {
            throw .invalidBaseURL
        }

        let normalizedPath = normalizeBasePath(components.path)
        let resolvedPort = components.port ?? 443
        return EndpointComponents(
            scheme: scheme,
            host: host,
            port: resolvedPort,
            basePath: normalizedPath
        )
    }

    public static func clampTemperature(_ value: Double) -> Double {
        let bounded = min(max(value, temperatureRange.lowerBound), temperatureRange.upperBound)
        return (bounded * 100).rounded() / 100
    }

    public static func clampMaxTokens(_ value: Int) -> Int {
        min(max(value, maxTokensRange.lowerBound), maxTokensRange.upperBound)
    }

    private static func normalizeBasePath(_ rawPath: String) -> String {
        var path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }

        let removableSuffixes = [
            "/chat/completions",
            "/completions",
            "/responses",
            "/models",
        ]
        for suffix in removableSuffixes where path.lowercased().hasSuffix(suffix) {
            path.removeLast(suffix.count)
            break
        }
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }

        if path.isEmpty || path == "/" {
            return "/v1"
        }
        return path.hasPrefix("/") ? path : "/\(path)"
    }

    private static func formatNormalizedBaseURL(from endpoint: EndpointComponents) -> String {
        let portSegment = endpoint.port == 443 ? "" : ":\(endpoint.port)"
        return "\(endpoint.scheme)://\(endpoint.host)\(portSegment)\(endpoint.basePath)"
    }
}
