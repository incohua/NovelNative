import Foundation

/// 面向某个服务端的请求入口：拼地址、带鉴权头、控制超时、校验状态码、统一错误类型。
///
/// 具体接口（例如文生图）以扩展方法的形式加在各自的功能目录里，不在这里堆积。
public struct APIClient: Sendable {
    private static let correlationAlphabet: [Character] = Array(
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
    )

    /// 生成 6 位字母数字请求追踪 ID（对齐官方 `x-correlation-id` 协议）。
    public static func makeCorrelationID() -> String {
        String((0..<6).compactMap { _ in correlationAlphabet.randomElement() })
    }

    public static let defaultTimeoutInterval: TimeInterval = 180

    public let server: ServerProfile
    public let timeoutInterval: TimeInterval
    private let token: String?
    private let http: any HTTPClient

    public init(
        server: ServerProfile,
        token: String?,
        http: any HTTPClient,
        timeoutInterval: TimeInterval = APIClient.defaultTimeoutInterval
    ) {
        self.server = server
        self.token = token
        self.http = http
        self.timeoutInterval = max(5, timeoutInterval)
    }

    /// 按当前服务端类型与协议形态创建对应的 `ImageService` 实现。
    public func makeImageService() -> any ImageService {
        switch server.kind {
        case .official:
            return OfficialNovelAIService(client: self)
        case .custom:
            switch server.apiStyle {
            case .novelAI:
                return NovelAIRelayService(client: self)
            case .openAIImages:
                return OpenAIImagesService(client: self)
            }
        }
    }

    /// 发送请求，返回 2xx 响应体；其余情况一律抛 `APIError`。
    public func send(
        _ path: String,
        method: String = "POST",
        queryItems: [URLQueryItem] = [],
        body: Data? = nil,
        contentType: String = "application/json",
        accept: String? = nil
    ) async throws(APIError) -> Data {
        let request = try buildRequest(
            path: path,
            method: method,
            queryItems: queryItems,
            body: body,
            contentType: contentType,
            accept: accept,
            timeoutOverride: nil
        )

        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await http.data(for: request)
        } catch let error as APIError {
            throw error
        } catch let error as URLError {
            Log.network.error("请求失败 \(path, privacy: .public): \(error.code.rawValue)")
            throw .transport(error.code)
        } catch {
            Log.network.error(
                "请求失败 \(path, privacy: .public): \(String(describing: type(of: error)), privacy: .public)")
            throw .invalidResponse
        }

        guard (200..<300).contains(response.statusCode) else {
            let correlationID = request.value(forHTTPHeaderField: "x-correlation-id") ?? "-"
            Log.network.notice(
                "非 2xx 响应 \(path, privacy: .public): \(response.statusCode) cid=\(correlationID, privacy: .public)"
            )
            throw APIError.from(status: response.statusCode, body: data)
        }
        return data
    }

    /// 发起流式请求，先校验 token、连接错误与 2xx 状态码，再返回原始字节分片流。
    public func sendStream(
        _ path: String,
        method: String = "POST",
        queryItems: [URLQueryItem] = [],
        body: Data? = nil,
        contentType: String = "application/json",
        accept: String = "text/event-stream"
    ) async throws(APIError) -> AsyncThrowingStream<Data, any Error> {
        let request = try buildRequest(
            path: path,
            method: method,
            queryItems: queryItems,
            body: body,
            contentType: contentType,
            accept: accept,
            timeoutOverride: nil
        )

        let chunkStream: AsyncThrowingStream<Data, any Error>
        let response: HTTPURLResponse
        do {
            (chunkStream, response) = try await http.stream(for: request)
        } catch let error as APIError {
            throw error
        } catch let error as URLError {
            Log.network.error("流式请求失败 \(path, privacy: .public): \(error.code.rawValue)")
            throw .transport(error.code)
        } catch {
            Log.network.error(
                "流式请求失败 \(path, privacy: .public): \(String(describing: type(of: error)), privacy: .public)")
            throw .invalidResponse
        }

        guard (200..<300).contains(response.statusCode) else {
            var errorBody = Data()
            do {
                for try await chunk in chunkStream {
                    errorBody.append(chunk)
                    if errorBody.count > 65_536 { break }
                }
            } catch {
                // 非 2xx 时忽略错误流尾部的读取异常，按状态码生成错误
            }
            let correlationID = request.value(forHTTPHeaderField: "x-correlation-id") ?? "-"
            Log.network.notice(
                "流式非 2xx 响应 \(path, privacy: .public): \(response.statusCode) cid=\(correlationID, privacy: .public)"
            )
            throw APIError.from(status: response.statusCode, body: errorBody)
        }

        return chunkStream
    }

    /// 零扣点探测当前服务端连通性与鉴权状态（委托给对应的 `ImageService` 协议实现）。
    public func probeConnection() async throws(APIError) {
        try await makeImageService().probeConnection()
    }

    func probeEmptyValidation(at path: String) async throws(APIError) {
        let probeTimeout = min(timeoutInterval, 30)
        let request = try buildRequest(
            path: path,
            method: "POST",
            queryItems: [],
            body: Data("{}".utf8),
            contentType: "application/json",
            accept: "application/json",
            timeoutOverride: probeTimeout
        )

        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await http.data(for: request)
        } catch let error as APIError {
            throw error
        } catch let error as URLError {
            Log.network.error("连接探测失败: \(error.code.rawValue)")
            throw .transport(error.code)
        } catch {
            throw .invalidResponse
        }

        switch response.statusCode {
        case 400, 422:
            return
        case 401, 402, 403, 429, 500...599:
            throw APIError.from(status: response.statusCode, body: data)
        case 404, 405:
            throw .http(status: response.statusCode, message: nil)
        default:
            // 空请求体不可能合法生成图像；若返回 2xx 说明命中了网关静态兜底页（路径前缀错误）
            throw .http(status: 404, message: nil)
        }
    }

    /// 单张外链图像允许拉取的最大响应体字节数（32 MiB），防止恶意或异常响应耗尽内存。
    public static let maxRemoteImageBytes = 32 * 1024 * 1024

    public func fetchRemoteImageData(from url: URL) async throws(APIError) -> Data {
        guard url.scheme?.lowercased() == "https",
            let targetComponents = URLComponents(url: url, resolvingAgainstBaseURL: false),
            targetComponents.user == nil,
            targetComponents.password == nil,
            let targetHost = targetComponents.host?.lowercased(),
            !targetHost.isEmpty
        else {
            throw .invalidResponse
        }

        let serverComponents = URLComponents(url: server.baseURL, resolvingAgainstBaseURL: false)
        let serverHost = serverComponents?.host?.lowercased()
        let serverPort = serverComponents?.port ?? 443
        let targetPort = targetComponents.port ?? 443
        let isSameOriginAsServer = (targetHost == serverHost && targetPort == serverPort)

        if !isSameOriginAsServer && !ImagePayloadDecoder.isSafeRemoteImageURL(url) {
            throw .invalidResponse
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeoutInterval
        // 仅当外链与当前服务端严格同源（主机与端口一致）时才附带 Bearer，防止密钥泄露给外部图床或同主机其他端口服务
        if let token, !token.isEmpty, isSameOriginAsServer {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let chunkStream: AsyncThrowingStream<Data, any Error>
        let response: HTTPURLResponse
        do {
            (chunkStream, response) = try await http.stream(for: request)
        } catch let error as APIError {
            throw error
        } catch let error as URLError {
            throw .transport(error.code)
        } catch {
            throw .invalidResponse
        }

        if response.expectedContentLength > Int64(Self.maxRemoteImageBytes) {
            throw .invalidResponse
        }

        var data = Data()
        do {
            for try await chunk in chunkStream {
                if data.count + chunk.count > Self.maxRemoteImageBytes {
                    throw APIError.invalidResponse
                }
                data.append(chunk)
            }
        } catch let error as APIError {
            throw error
        } catch let error as URLError {
            throw .transport(error.code)
        } catch {
            throw .invalidResponse
        }

        guard (200..<300).contains(response.statusCode) else {
            throw APIError.from(status: response.statusCode, body: data)
        }
        guard !data.isEmpty else {
            throw .invalidResponse
        }
        return data
    }

    private func buildRequest(
        path: String,
        method: String,
        queryItems: [URLQueryItem],
        body: Data?,
        contentType: String,
        accept: String?,
        timeoutOverride: TimeInterval?
    ) throws(APIError) -> URLRequest {
        guard let token, !token.isEmpty else { throw .missingToken }

        let endpointURL = server.endpoint(path)
        let targetURL: URL
        if queryItems.isEmpty {
            targetURL = endpointURL
        } else {
            guard var components = URLComponents(url: endpointURL, resolvingAgainstBaseURL: false) else {
                throw .invalidResponse
            }
            components.queryItems = (components.queryItems ?? []) + queryItems
            guard let composed = components.url else {
                throw .invalidResponse
            }
            targetURL = composed
        }

        var request = URLRequest(url: targetURL)
        request.httpMethod = method
        request.timeoutInterval = timeoutOverride ?? timeoutInterval
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(Self.makeCorrelationID(), forHTTPHeaderField: "x-correlation-id")
        if let accept, !accept.isEmpty {
            request.setValue(accept, forHTTPHeaderField: "Accept")
        }
        if let body {
            request.httpBody = body
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        return request
    }
}
