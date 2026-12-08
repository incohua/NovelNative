import Foundation
import Synchronization
import Testing

@testable import NovelCore

/// 记录收到的请求并返回预设响应或分片流的桩实现。
private final class StubHTTPClient: HTTPClient {
    private let dataHandler: @Sendable (URLRequest) throws -> (Data, Int)
    private let streamHandler: (@Sendable (URLRequest) throws -> ([Data], Int))?
    private let requests = Mutex<[URLRequest]>([])

    init(
        result: @escaping @Sendable (URLRequest) throws -> (Data, Int),
        streamChunks: (@Sendable (URLRequest) throws -> ([Data], Int))? = nil
    ) {
        self.dataHandler = result
        self.streamHandler = streamChunks
    }

    var lastRequest: URLRequest? { requests.withLock { $0.last } }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.withLock { $0.append(request) }
        let (data, status) = try dataHandler(request)
        let url = try #require(request.url)
        let response = try #require(
            HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
        )
        return (data, response)
    }

    func stream(for request: URLRequest) async throws -> (AsyncThrowingStream<Data, any Error>, HTTPURLResponse) {
        guard let streamHandler else {
            let (payload, response) = try await data(for: request)
            let single = AsyncThrowingStream<Data, any Error> { continuation in
                if !payload.isEmpty { continuation.yield(payload) }
                continuation.finish()
            }
            return (single, response)
        }

        requests.withLock { $0.append(request) }
        let (chunks, status) = try streamHandler(request)
        let url = try #require(request.url)
        let response = try #require(
            HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
        )
        let stream = AsyncThrowingStream<Data, any Error> { continuation in
            for chunk in chunks {
                continuation.yield(chunk)
            }
            continuation.finish()
        }
        return (stream, response)
    }
}

struct APIClientTests {
    @Test("请求带上 Bearer token 和完整地址")
    func sendsAuthorizedRequest() async throws {
        let http = StubHTTPClient { _ in (Data("ok".utf8), 200) }
        let client = APIClient(server: .official, token: "pst-test", http: http)

        let data = try await client.send("ai/generate-image", body: Data("{}".utf8))

        #expect(data == Data("ok".utf8))
        let request = try #require(http.lastRequest)
        #expect(request.url?.absoluteString == "https://image.novelai.net/ai/generate-image")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer pst-test")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let correlationID = try #require(request.value(forHTTPHeaderField: "x-correlation-id"))
        #expect(correlationID.count == 6)
        #expect(correlationID.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) })
    }

    @Test("Query 参数与自定义路径前缀正确拼接")
    func appendsQueryItemsPreservingPathPrefix() async throws {
        let relay = try ServerProfile.custom(name: "中转", baseURLString: "https://relay.example.com/nai/")
        let http = StubHTTPClient { _ in (Data("[]".utf8), 200) }
        let client = APIClient(server: relay, token: "pst-test", http: http)

        _ = try await client.send(
            "ai/generate-image/suggest-tags",
            method: "GET",
            queryItems: [
                URLQueryItem(name: "model", value: "nai-diffusion-4-5-full"),
                URLQueryItem(name: "prompt", value: "1girl"),
            ],
            accept: "application/json"
        )

        let request = try #require(http.lastRequest)
        let url = try #require(request.url)
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.path == "/nai/ai/generate-image/suggest-tags")
        #expect(components.queryItems?.contains(URLQueryItem(name: "model", value: "nai-diffusion-4-5-full")) == true)
        #expect(components.queryItems?.contains(URLQueryItem(name: "prompt", value: "1girl")) == true)
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
    }

    @Test("没有 token 时不发请求")
    func missingTokenFailsFast() async {
        let http = StubHTTPClient { _ in (Data(), 200) }
        let client = APIClient(server: .official, token: nil, http: http)

        await #expect(throws: APIError.missingToken) {
            try await client.send("ai/generate-image")
        }
        #expect(http.lastRequest == nil)
    }

    @Test(
        "按状态码归类错误",
        arguments: [
            (401, APIError.unauthorized),
            (402, .insufficientCredits(message: "额度不足")),
            (403, .forbidden(message: "额度不足")),
            (429, .rateLimited),
            (503, .server(status: 503, message: "额度不足")),
            (400, .http(status: 400, message: "额度不足")),
        ]
    )
    func mapsStatusCodes(status: Int, expected: APIError) async {
        let body = Data(#"{"statusCode":0,"message":"额度不足"}"#.utf8)
        let client = APIClient(server: .official, token: "pst-test", http: StubHTTPClient { _ in (body, status) })

        await #expect(throws: expected) {
            try await client.send("ai/generate-image")
        }
    }

    @Test("离线桩让请求以未联网失败")
    func offlineClientFails() async {
        let client = APIClient(server: .official, token: "pst-test", http: OfflineHTTPClient())

        await #expect(throws: APIError.transport(.notConnectedToInternet)) {
            try await client.send("ai/generate-image")
        }
    }

    @Test("网络层错误转成 transport")
    func mapsURLError() async {
        let client = APIClient(
            server: .official,
            token: "pst-test",
            http: StubHTTPClient { _ in throw URLError(.timedOut) }
        )

        await #expect(throws: APIError.transport(.timedOut)) {
            try await client.send("ai/generate-image")
        }
    }

    @Test("流式请求按分片输出且非 2xx 映射为 APIError")
    func streamReceivesChunksAndMapsErrors() async throws {
        let okHTTP = StubHTTPClient(
            result: { _ in (Data(), 200) },
            streamChunks: { _ in ([Data("a".utf8), Data("b".utf8)], 200) }
        )
        let okClient = APIClient(server: .official, token: "pst-test", http: okHTTP)
        let stream = try await okClient.sendStream("ai/generate-image-stream", body: Data("{}".utf8))
        var collected = Data()
        for try await chunk in stream {
            collected.append(chunk)
        }
        #expect(collected == Data("ab".utf8))

        let errBody = Data(#"{"message":"Not enough Anlas"}"#.utf8)
        let errHTTP = StubHTTPClient(
            result: { _ in (Data(), 402) },
            streamChunks: { _ in ([errBody], 402) }
        )
        let errClient = APIClient(server: .official, token: "pst-test", http: errHTTP)

        await #expect(throws: APIError.insufficientCredits(message: "Not enough Anlas")) {
            _ = try await errClient.sendStream("ai/generate-image-stream")
        }
    }

    @Test("timeoutInterval 传递至 URLRequest 且支持解析 detail 与嵌套 error.message")
    func propagatesTimeoutAndParsesHeterogeneousErrors() async throws {
        let http = StubHTTPClient { _ in (Data(#"{"detail":"API 秘钥已过期"}"#.utf8), 403) }
        let client = APIClient(server: .official, token: "sk-test", http: http, timeoutInterval: 240)

        await #expect(throws: APIError.forbidden(message: "API 秘钥已过期")) {
            _ = try await client.send("ai/generate-image", body: Data("{}".utf8))
        }
        let req = try #require(http.lastRequest)
        #expect(req.timeoutInterval == 240)

        let nestedBody = Data(#"{"error":{"message":"模型权限不足"}}"#.utf8)
        let nestedClient = APIClient(
            server: .official,
            token: "sk-test",
            http: StubHTTPClient { _ in (nestedBody, 403) }
        )
        await #expect(throws: APIError.forbidden(message: "模型权限不足")) {
            _ = try await nestedClient.send("ai/generate-image")
        }
    }

    @Test("自定义服务端 probeConnection 区分鉴权通过(422)、秘钥错误(401)与静态路径兜底(200)")
    func customProbeConnectionBehavior() async throws {
        let custom = try ServerProfile.custom(name: "中转", baseURLString: "https://relay.example.com/novelai")

        let validProbeClient = APIClient(
            server: custom,
            token: "sk-valid",
            http: StubHTTPClient { _ in (Data(#"{"detail":"Field required"}"#.utf8), 422) }
        )
        try await validProbeClient.probeConnection()

        let unauthClient = APIClient(
            server: custom,
            token: "sk-bad",
            http: StubHTTPClient { _ in (Data(#"{"detail":"API 秘钥不存在"}"#.utf8), 401) }
        )
        await #expect(throws: APIError.unauthorized) {
            try await unauthClient.probeConnection()
        }

        let wrongPathClient = APIClient(
            server: custom,
            token: "sk-valid",
            http: StubHTTPClient { _ in (Data(#"{"error":"File not found"}"#.utf8), 200) }
        )
        await #expect(throws: APIError.http(status: 404, message: nil)) {
            try await wrongPathClient.probeConnection()
        }
    }
}
