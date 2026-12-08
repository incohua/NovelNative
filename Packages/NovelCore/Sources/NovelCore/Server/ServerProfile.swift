import Foundation

/// 一个图像生成服务端：NovelAI 官方，或兼容 NovelAI / OpenAI Images 接口的第三方服务。
public struct ServerProfile: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// NovelAI 官方服务。
        case official
        /// 用户自定义的第三方兼容服务。
        case custom
    }

    public var id: UUID
    public var name: String
    public var baseURL: URL
    public var kind: Kind
    public var apiStyle: ServerAPIStyle

    public init(
        id: UUID = UUID(),
        name: String,
        baseURL: URL,
        kind: Kind,
        apiStyle: ServerAPIStyle = .novelAI
    ) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.kind = kind
        self.apiStyle = kind == .official ? .novelAI : apiStyle
    }

    /// NovelAI 官方图像服务。id 固定，保证钥匙串里的 token 能跨版本找回。
    // swift-format-ignore: NeverForceUnwrap
    public static let official = ServerProfile(
        id: UUID(uuidString: "6E6F7665-6C61-4900-8000-000000000001")!,
        name: "NovelAI",
        baseURL: URL(string: "https://image.novelai.net")!,
        kind: .official,
        apiStyle: .novelAI
    )

    /// 校验并规范化用户填写的第三方服务地址。
    ///
    /// 只接受 https；允许带路径前缀（例如 `/novelai` 或 `/v1`），自动剥离误填的生图尾路径，拒绝网页 HTML 地址、query 和 fragment。
    public static func custom(
        id: UUID = UUID(),
        name: String,
        baseURLString: String,
        apiStyle: ServerAPIStyle? = nil
    ) throws(ServerProfileError) -> ServerProfile {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { throw .emptyName }

        var text = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }

        guard var components = URLComponents(string: text),
            let scheme = components.scheme?.lowercased(),
            let host = components.host, !host.isEmpty
        else { throw .invalidURL }
        guard scheme == "https" else { throw .insecureScheme }
        guard components.user == nil, components.password == nil else { throw .invalidURL }
        guard components.query == nil, components.fragment == nil else { throw .invalidURL }

        let lowerPath = components.path.lowercased()
        if lowerPath.hasSuffix(".html") || lowerPath.hasSuffix(".htm") {
            throw .invalidURL
        }

        components.path = normalizeEndpointSuffix(in: components.path)
        guard let url = components.url else { throw .invalidURL }

        let resolvedStyle: ServerAPIStyle
        if let apiStyle {
            resolvedStyle = apiStyle
        } else if components.path.lowercased().hasSuffix("/v1") {
            resolvedStyle = .openAIImages
        } else {
            resolvedStyle = .novelAI
        }

        return ServerProfile(
            id: id,
            name: trimmedName,
            baseURL: url,
            kind: .custom,
            apiStyle: resolvedStyle
        )
    }

    /// 当前服务是否支持按需探测 `/user/subscription` 订阅与额度接口（官方及任意兼容该端点的中转，含 `/v1` 入口）。
    public var supportsSubscriptionQuery: Bool {
        true
    }

    /// 当前服务协议是否支持 Vibe Transfer（`/ai/encode-vibe` 与 `reference_image_multiple`）。
    public var supportsVibeTransfer: Bool {
        apiStyle != .openAIImages
    }

    /// 当前服务协议是否支持角色参考图（`director_reference_images`）。
    public var supportsDirectorReferences: Bool {
        apiStyle != .openAIImages
    }

    /// 当前服务协议是否支持图生图与局部重绘（`img2img` / `infill`）。
    public var supportsImg2Img: Bool {
        apiStyle != .openAIImages
    }

    /// 当前服务协议是否支持 4x 放大与 Director 精修工具（`/ai/upscale`、`/ai/augment-image`）。
    public var supportsImageTools: Bool {
        apiStyle != .openAIImages
    }

    /// 拼出某个接口的完整地址，保留 baseURL 里的路径前缀。
    public func endpoint(_ path: String) -> URL {
        baseURL.appending(path: path)
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case baseURL
        case kind
        case apiStyle
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedKind = try container.decode(Kind.self, forKey: .kind)
        let decodedStyle = try container.decodeIfPresent(ServerAPIStyle.self, forKey: .apiStyle) ?? .novelAI
        let decodedURL = try container.decode(URL.self, forKey: .baseURL)
        guard decodedURL.scheme?.lowercased() == "https",
            let decodedComponents = URLComponents(url: decodedURL, resolvingAgainstBaseURL: false),
            let host = decodedComponents.host, !host.isEmpty,
            decodedComponents.user == nil,
            decodedComponents.password == nil
        else {
            throw DecodingError.dataCorruptedError(
                forKey: .baseURL,
                in: container,
                debugDescription: "ServerProfile baseURL must be a valid HTTPS URL without embedded credentials."
            )
        }
        self.id = try container.decode(UUID.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.baseURL = decodedURL
        self.kind = decodedKind
        self.apiStyle = decodedKind == .official ? .novelAI : decodedStyle
    }

    private static func normalizeEndpointSuffix(in rawPath: String) -> String {
        var path = rawPath
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        let removableSuffixes = [
            "/ai/generate-image-stream",
            "/ai/generate-image",
            "/images/generations",
        ]
        for suffix in removableSuffixes where path.lowercased().hasSuffix(suffix) {
            path.removeLast(suffix.count)
            break
        }
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path == "/" ? "" : path
    }
}
