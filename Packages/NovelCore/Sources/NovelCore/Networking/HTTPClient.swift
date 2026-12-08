import Foundation
import Synchronization

/// 网络传输的唯一出口。业务代码依赖这个协议，测试里换成桩实现。
public protocol HTTPClient: Sendable {
    /// 发送请求并一次性等待完整响应体。
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)

    /// 发送请求并按网络分片流式返回响应体，在收到 HTTP 响应头后立即返回。
    func stream(for request: URLRequest) async throws -> (AsyncThrowingStream<Data, any Error>, HTTPURLResponse)

    /// 下载大响应体到临时文件并持续回调 `(已接收字节数, 预期总字节数)`；调用方负责在消费后移动或删除返回的临时文件。
    func download(
        for request: URLRequest,
        onProgress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> (URL, HTTPURLResponse)
}

extension HTTPClient {
    /// 默认把 `data(for:)` 包装为单分片流，便于只需简单响应的测试桩实现协议。
    public func stream(
        for request: URLRequest
    ) async throws -> (AsyncThrowingStream<Data, any Error>, HTTPURLResponse) {
        let (payload, response) = try await data(for: request)
        let stream = AsyncThrowingStream<Data, any Error> { continuation in
            if !payload.isEmpty {
                continuation.yield(payload)
            }
            continuation.finish()
        }
        return (stream, response)
    }

    /// 默认基于 `stream(for:)` 流式落盘到临时文件，兼容既有仅实现 `data(for:)` / `stream(for:)` 的测试桩。
    public func download(
        for request: URLRequest,
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> (URL, HTTPURLResponse) {
        let (chunkStream, response) = try await stream(for: request)
        let fileManager = FileManager.default
        let tempURL = fileManager.temporaryDirectory.appending(
            path: "novelnative-download-\(UUID().uuidString).tmp",
            directoryHint: .notDirectory
        )
        guard fileManager.createFile(atPath: tempURL.path(percentEncoded: false), contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }

        guard (200..<300).contains(response.statusCode) else {
            return (tempURL, response)
        }

        let handle: FileHandle
        do {
            handle = try FileHandle(forWritingTo: tempURL)
        } catch {
            try? fileManager.removeItem(at: tempURL)
            throw error
        }

        var receivedBytes: Int64 = 0
        let expectedBytes = response.expectedContentLength
        do {
            for try await chunk in chunkStream {
                try Task.checkCancellation()
                if !chunk.isEmpty {
                    try handle.write(contentsOf: chunk)
                    receivedBytes += Int64(chunk.count)
                    onProgress?(receivedBytes, expectedBytes)
                }
            }
            try handle.close()
            return (tempURL, response)
        } catch {
            try? handle.close()
            try? fileManager.removeItem(at: tempURL)
            throw error
        }
    }
}

/// 基于系统原生 `URLSession`、`URLSession.bytes(for:)` 与 `URLSession.download(for:delegate:)` 的生产网络传输实现。
public struct URLSessionHTTPClient: HTTPClient {
    private let session: URLSession
    #if os(iOS)
        private let usesBackgroundTransportForPaidPosts: Bool
    #endif

    public init(session: URLSession? = nil) {
        self.session = session ?? Self.makeDefaultSession()
        #if os(iOS)
            self.usesBackgroundTransportForPaidPosts = session == nil
        #endif
    }

    /// 创建禁用磁盘 URLCache 与 Cookie 存储的安全 `URLSessionConfiguration`。
    public static func makeHardenedSessionConfiguration(
        timeoutIntervalForRequest: TimeInterval,
        timeoutIntervalForResource: TimeInterval
    ) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.timeoutIntervalForRequest = timeoutIntervalForRequest
        configuration.timeoutIntervalForResource = timeoutIntervalForResource
        return configuration
    }

    /// 创建挂载重定向安全拦截器且禁用磁盘缓存/Cookie 的 `URLSession`。
    public static func makeHardenedSession(
        timeoutIntervalForRequest: TimeInterval,
        timeoutIntervalForResource: TimeInterval
    ) -> URLSession {
        let configuration = makeHardenedSessionConfiguration(
            timeoutIntervalForRequest: timeoutIntervalForRequest,
            timeoutIntervalForResource: timeoutIntervalForResource
        )
        return URLSession(configuration: configuration, delegate: SecureHTTPRedirectDelegate.shared, delegateQueue: nil)
    }

    /// 校验并净化 HTTP 重定向请求：
    /// 1. 仅允许重定向到无内嵌凭据的 HTTPS 地址；
    /// 2. 跨 origin（协议/主机/端口任一变化）时禁止 307/308 重放携带鉴权头的请求，
    ///    对其余合法跨域跳转（如公开 CDN 下载 302）自动剥离鉴权与 Cookie 请求头。
    public static func sanitizedRedirectRequest(
        originalRequest: URLRequest?,
        response: HTTPURLResponse,
        proposedRequest: URLRequest
    ) -> URLRequest? {
        guard let targetURL = proposedRequest.url,
            targetURL.scheme?.lowercased() == "https",
            let targetComponents = URLComponents(url: targetURL, resolvingAgainstBaseURL: false),
            let targetHost = targetComponents.host?.lowercased(), !targetHost.isEmpty,
            targetComponents.user == nil,
            targetComponents.password == nil
        else {
            return nil
        }

        let originalURL = originalRequest?.url ?? response.url
        let isSameOrigin: Bool
        if let originalURL,
            let origComponents = URLComponents(url: originalURL, resolvingAgainstBaseURL: false),
            let origHost = origComponents.host?.lowercased()
        {
            let origPort = origComponents.port ?? (origComponents.scheme?.lowercased() == "https" ? 443 : 80)
            let targetPort = targetComponents.port ?? 443
            isSameOrigin =
                origComponents.scheme?.lowercased() == "https"
                && origHost == targetHost
                && origPort == targetPort
        } else {
            isSameOrigin = false
        }

        if isSameOrigin {
            return proposedRequest
        }

        let hadAuthHeader =
            originalRequest?.value(forHTTPHeaderField: "Authorization") != nil
            || originalRequest?.value(forHTTPHeaderField: "x-api-key") != nil
            || proposedRequest.value(forHTTPHeaderField: "Authorization") != nil
            || proposedRequest.value(forHTTPHeaderField: "x-api-key") != nil
        if hadAuthHeader && (response.statusCode == 307 || response.statusCode == 308) {
            return nil
        }

        var sanitized = proposedRequest
        sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
        sanitized.setValue(nil, forHTTPHeaderField: "x-api-key")
        sanitized.setValue(nil, forHTTPHeaderField: "Cookie")
        return sanitized
    }

    private static func makeDefaultSession() -> URLSession {
        makeHardenedSession(timeoutIntervalForRequest: 180, timeoutIntervalForResource: 600)
    }

    #if os(iOS)
        internal func shouldRouteToBackgroundTransport(_ request: URLRequest) -> Bool {
            guard usesBackgroundTransportForPaidPosts else {
                return false
            }
            guard PendingGenerationRecoveryStore.currentTaskID != nil else {
                return false
            }
            return request.httpMethod?.uppercased() == "POST" && (request.httpBody?.count ?? 0) > 2
        }
    #endif

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        #if os(iOS)
            if shouldRouteToBackgroundTransport(request) {
                return try await BackgroundURLSessionTransport.shared.data(for: request)
            }
        #endif
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw APIError.invalidResponse
        }
        return (data, httpResponse)
    }

    public func stream(
        for request: URLRequest
    ) async throws -> (AsyncThrowingStream<Data, any Error>, HTTPURLResponse) {
        #if os(iOS)
            if shouldRouteToBackgroundTransport(request) {
                return try await BackgroundURLSessionTransport.shared.stream(for: request)
            }
        #endif
        let (asyncBytes, response) = try await session.bytes(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw APIError.invalidResponse
        }

        let chunkStream = AsyncThrowingStream<Data, any Error> { continuation in
            let readerTask = Task {
                var buffer: [UInt8] = []
                buffer.reserveCapacity(16_384)
                do {
                    for try await byte in asyncBytes {
                        if Task.isCancelled {
                            break
                        }
                        buffer.append(byte)
                        if byte == 0x0A || buffer.count >= 16_384 {
                            continuation.yield(Data(buffer))
                            buffer.removeAll(keepingCapacity: true)
                        }
                    }
                    if !Task.isCancelled && !buffer.isEmpty {
                        continuation.yield(Data(buffer))
                    }
                    continuation.finish()
                } catch {
                    if !Task.isCancelled && !buffer.isEmpty {
                        continuation.yield(Data(buffer))
                    }
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                readerTask.cancel()
            }
        }
        return (chunkStream, httpResponse)
    }

    public func download(
        for request: URLRequest,
        onProgress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> (URL, HTTPURLResponse) {
        let progressDelegate = onProgress.map(DownloadProgressDelegate.init(onProgress:))
        let (tempURL, response) = try await session.download(for: request, delegate: progressDelegate)
        guard let httpResponse = response as? HTTPURLResponse else {
            try? FileManager.default.removeItem(at: tempURL)
            throw APIError.invalidResponse
        }
        return (tempURL, httpResponse)
    }
}

private final class SecureHTTPRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = SecureHTTPRedirectDelegate()

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(
            URLSessionHTTPClient.sanitizedRedirectRequest(
                originalRequest: task.originalRequest,
                response: response,
                proposedRequest: request
            )
        )
    }
}

private final class DownloadProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private let observation = Mutex<NSKeyValueObservation?>(nil)

    init(onProgress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.onProgress = onProgress
        super.init()
    }

    deinit {
        invalidateObservation()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(
            URLSessionHTTPClient.sanitizedRedirectRequest(
                originalRequest: task.originalRequest,
                response: response,
                proposedRequest: request
            )
        )
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        let callback = onProgress
        let token = task.observe(\.countOfBytesReceived, options: [.new]) { observedTask, _ in
            let received = observedTask.countOfBytesReceived
            guard received > 0 else { return }
            callback(received, observedTask.countOfBytesExpectedToReceive)
        }
        observation.withLock { existing in
            existing?.invalidate()
            existing = token
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        invalidateObservation()
    }

    private func invalidateObservation() {
        observation.withLock { existing in
            existing?.invalidate()
            existing = nil
        }
    }
}
