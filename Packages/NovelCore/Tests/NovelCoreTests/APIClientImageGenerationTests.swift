import Foundation
import Synchronization
import Testing

@testable import NovelCore

private final class GenerationStubHTTPClient: HTTPClient {
    private let handler: @Sendable (URLRequest) throws -> (Data, Int)
    private let streamHandler: (@Sendable (URLRequest) throws -> ([Data], Int))?
    private let requests = Mutex<[URLRequest]>([])

    init(
        handler: @escaping @Sendable (URLRequest) throws -> (Data, Int) = { _ in (Data(), 200) },
        streamHandler: (@Sendable (URLRequest) throws -> ([Data], Int))? = nil
    ) {
        self.handler = handler
        self.streamHandler = streamHandler
    }

    var allRequests: [URLRequest] { requests.withLock { $0 } }
    var lastRequest: URLRequest? { requests.withLock { $0.last } }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.withLock { $0.append(request) }
        let (data, status) = try handler(request)
        let url = try #require(request.url)
        let response = try #require(
            HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
        )
        return (data, response)
    }

    func stream(for request: URLRequest) async throws -> (AsyncThrowingStream<Data, any Error>, HTTPURLResponse) {
        guard let streamHandler else {
            let (payload, response) = try await data(for: request)
            let stream = AsyncThrowingStream<Data, any Error> { continuation in
                if !payload.isEmpty { continuation.yield(payload) }
                continuation.finish()
            }
            return (stream, response)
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

struct APIClientImageGenerationTests {
    private static let samplePNGBase64 =
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGNgAAIAAAUAAXpeqz8AAAAASUVORK5CYII="

    @Test("generateImages 通过 ZIPFoundation 解压 ZIP 响应并返回图片")
    func generatesImagesFromZipResponse() async throws {
        let pngData = try #require(Data(base64Encoded: Self.samplePNGBase64))
        let zipData = try TestZipBuilder.build(entries: [
            (name: "image_0.png", data: pngData, method: 8)
        ])

        let http = GenerationStubHTTPClient { _ in (zipData, 200) }
        let client = APIClient(server: .official, token: "pst-test", http: http)

        let images = try await client.generateImages(
            ImageGenerationParams(prompt: "1girl, cute", seed: 100)
        )

        #expect(images.count == 1)
        #expect(images[0].data == pngData)
        #expect(http.lastRequest?.url?.absoluteString == "https://image.novelai.net/ai/generate-image")
        #expect(http.lastRequest?.value(forHTTPHeaderField: "Accept") == nil)
    }

    @Test("generateImages 在 acceptJSON 为 true 时设置 Accept 头并解码 JSON")
    func generatesImagesFromJSONResponse() async throws {
        let url = try #require(Bundle.module.url(forResource: "generate_image_response", withExtension: "json"))
        let jsonData = try Data(contentsOf: url)

        let http = GenerationStubHTTPClient { _ in (jsonData, 201) }
        let client = APIClient(server: .official, token: "pst-test", http: http)

        let images = try await client.generateImages(
            ImageGenerationParams(prompt: "1girl", seed: 424_242),
            acceptJSON: true
        )

        #expect(images.count == 1)
        #expect(images[0].seed == 424_242)
        #expect(http.lastRequest?.value(forHTTPHeaderField: "Accept") == "application/json")
    }

    @Test("OfficialNovelAIService 通过 EventSource 逐帧解析 SSE 中间图与终图")
    func streamsIntermediateAndFinalEvents() async throws {
        let url = try #require(Bundle.module.url(forResource: "sse_stream_sample", withExtension: "txt"))
        let sampleData = try Data(contentsOf: url)
        let splitPoint = sampleData.index(sampleData.startIndex, offsetBy: sampleData.count / 2)
        let chunk1 = Data(sampleData[..<splitPoint])
        let chunk2 = Data(sampleData[splitPoint...])

        let http = GenerationStubHTTPClient(streamHandler: { _ in ([chunk1, chunk2], 200) })
        let service = APIClient(server: .official, token: "pst-test", http: http).makeImageService()
        #expect(service.supportsLivePreviewStream == true)

        let stream = try await service.generateImageStream(ImageGenerationParams(prompt: "1girl", seed: 1))
        var received: [ImageStreamEvent] = []
        for try await event in stream {
            received.append(event)
        }

        #expect(received.count == 2)
        #expect(received[0].kind == .intermediate)
        #expect(received[1].kind == .final)
        #expect(http.lastRequest?.url?.absoluteString == "https://image.novelai.net/ai/generate-image-stream")
    }

    @Test("NovelAIRelayService 关闭实时流式标记，多张生成自动按 n_samples=1 串行请求")
    func relayServiceSerializesMultipleSamplesOverSyncEndpoint() async throws {
        let pngData = try #require(Data(base64Encoded: Self.samplePNGBase64))
        let zipData = try TestZipBuilder.build(entries: [
            (name: "image_0.png", data: pngData, method: 8)
        ])

        let relay = try ServerProfile.custom(name: "中转", baseURLString: "https://relay.example.com/novelai")
        let http = GenerationStubHTTPClient { _ in (zipData, 200) }
        let service = APIClient(server: relay, token: "sk-test", http: http).makeImageService()
        #expect(service.supportsLivePreviewStream == false)

        let images = try await service.generateImages(
            ImageGenerationParams(prompt: "1girl", seed: 10, sampleCount: 2)
        )
        #expect(images.count == 2)
        #expect(images[0].index == 0)
        #expect(images[1].index == 1)
        #expect(http.allRequests.count == 2)
        #expect(
            http.allRequests.allSatisfy {
                $0.url?.absoluteString == "https://relay.example.com/novelai/ai/generate-image"
            }
        )
    }

    @Test("NovelAIRelayService 多图串行中途失败时保留已生成的图片不丢失")
    func relayServicePreservesPartialImagesOnSubsequentFailure() async throws {
        let pngData = try #require(Data(base64Encoded: Self.samplePNGBase64))
        let zipData = try TestZipBuilder.build(entries: [
            (name: "image_0.png", data: pngData, method: 8)
        ])

        let attempt = Mutex<Int>(0)
        let relay = try ServerProfile.custom(name: "中转", baseURLString: "https://relay.example.com/novelai")
        let http = GenerationStubHTTPClient { _ in
            let current = attempt.withLock { value -> Int in
                value += 1
                return value
            }
            if current <= 2 {
                return (zipData, 200)
            }
            return (Data(#"{"message":"upstream timeout"}"#.utf8), 504)
        }
        let service = APIClient(server: relay, token: "sk-test", http: http).makeImageService()

        let images = try await service.generateImages(
            ImageGenerationParams(prompt: "1girl", seed: 10, sampleCount: 3)
        )
        #expect(images.count == 2)
        #expect(images[0].index == 0)
        #expect(images[1].index == 1)
    }

    @Test("OpenAIImagesService 对接 /v1/images/generations，自动去重 /v1 前缀且异源下载不泄露鉴权头")
    func openAIImagesServiceGeneratesAndProbesCleanly() async throws {
        let pngData = try #require(Data(base64Encoded: Self.samplePNGBase64))
        let v1Server = try ServerProfile.custom(
            name: "OpenAI 兼容",
            baseURLString: "https://relay.example.com/v1/"
        )
        #expect(v1Server.apiStyle == .openAIImages)

        let cdnAuthHeader = Mutex<String?>(nil)
        let http = GenerationStubHTTPClient { request in
            if request.url?.host == "cdn.example.net" {
                cdnAuthHeader.withLock { $0 = request.value(forHTTPHeaderField: "Authorization") }
                return (pngData, 200)
            }
            if request.httpBody == Data("{}".utf8) {
                return (Data(#"{"error":{"message":"prompt is required"}}"#.utf8), 400)
            }
            let json = #"{"created":1700000000,"data":[{"url":"https://cdn.example.net/img/out.png"}]}"#
            return (Data(json.utf8), 200)
        }

        let service = APIClient(server: v1Server, token: "sk-secret", http: http).makeImageService()
        #expect(service.supportsLivePreviewStream == false)

        try await service.probeConnection()

        let images = try await service.generateImages(
            ImageGenerationParams(model: .v5Full, prompt: "1girl, soft light", seed: 42)
        )
        #expect(images.count == 1)
        #expect(images[0].data == pngData)
        #expect(cdnAuthHeader.withLock { $0 } == nil)
        #expect(
            http.allRequests.first?.url?.absoluteString
                == "https://relay.example.com/v1/images/generations"
        )
    }

    @Test("OfficialNovelAIService 多张流式生图自动拆分为单张 n_samples=1 串行请求并递增 seed")
    func officialServiceSerializesMultiSampleStreamRequests() async throws {
        let sseFrame =
            "event: newImage\ndata: {\"event_type\":\"final\",\"samp_ix\":0,\"step_ix\":28,\"gen_id\":\"g1\",\"image\":\"\(Self.samplePNGBase64)\"}\n\n"
        let sseData = Data(sseFrame.utf8)

        let http = GenerationStubHTTPClient(
            streamHandler: { _ in ([sseData], 200) }
        )
        let service = APIClient(server: .official, token: "pst-test", http: http).makeImageService()
        #expect(service.supportsLivePreviewStream)

        let stream = try await service.generateImageStream(
            ImageGenerationParams(model: .v5Full, prompt: "1girl", seed: 100, sampleCount: 3)
        )

        var receivedIndices: [Int] = []
        for try await event in stream {
            if event.isFinal {
                receivedIndices.append(event.sampleIndex)
            }
        }

        #expect(receivedIndices == [0, 1, 2])
        #expect(http.allRequests.count == 3)

        var capturedNSamples: [Int] = []
        var capturedSeeds: [UInt32] = []
        for req in http.allRequests {
            let body = try #require(req.httpBody)
            let obj = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let params = try #require(obj["parameters"] as? [String: Any])
            capturedNSamples.append(try #require(params["n_samples"] as? Int))
            capturedSeeds.append(UInt32(try #require(params["seed"] as? Int)))
        }
        #expect(capturedNSamples == [1, 1, 1])
        #expect(capturedSeeds == [100, 101, 102])
    }

    @Test("OfficialNovelAIService 多张同步生图拆单串行且中途失败保留前序图片")
    func officialServicePreservesPartialImagesOnSubsequentFailure() async throws {
        let pngData = try #require(Data(base64Encoded: Self.samplePNGBase64))
        let zipData = try TestZipBuilder.build(entries: [
            (name: "image_0.png", data: pngData, method: 8)
        ])

        let attempt = Mutex<Int>(0)
        let http = GenerationStubHTTPClient { _ in
            let current = attempt.withLock { value -> Int in
                value += 1
                return value
            }
            if current <= 2 {
                return (zipData, 200)
            }
            return (Data(#"{"message":"rate limited"}"#.utf8), 429)
        }
        let service = APIClient(server: .official, token: "pst-test", http: http).makeImageService()

        let images = try await service.generateImages(
            ImageGenerationParams(model: .v5Full, prompt: "1girl", seed: 50, sampleCount: 3)
        )
        #expect(images.count == 2)
        #expect(images[0].index == 0)
        #expect(images[1].index == 1)
        #expect(http.allRequests.count == 3)
    }

    @Test("OpenAIImagesService 复用 composeEffectivePositivePrompt，正确拼接 V5 Text 与透明背景并剥离禁用词")
    func openAIImagesServiceComposesEffectiveV5Prompt() async throws {
        let pngJSON = #"{"data":[{"b64_json":"\#(Self.samplePNGBase64)"}]}"#
        let http = GenerationStubHTTPClient { _ in
            (Data(pngJSON.utf8), 200)
        }
        let server = ServerProfile(
            name: "Compat",
            baseURL: try #require(URL(string: "https://relay.example.com")),
            kind: .custom,
            apiStyle: .openAIImages
        )
        let service = APIClient(server: server, token: "sk-test", http: http).makeImageService()

        let params = ImageGenerationParams(
            model: .v5Full,
            prompt: #"1girl, /*disabled_tag*/, holding sign "HELLO""#,
            negativePrompt: "lowres, /*ignored_neg*/",
            qualityTagPreset: .standard,
            transparentBackground: true,
            autoTextRendering: true
        )
        let images = try await service.generateImages(params)
        #expect(images.count == 1)

        let body = try #require(http.allRequests.first?.httpBody)
        let obj = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let sentPrompt = try #require(obj["prompt"] as? String)
        #expect(!sentPrompt.contains("disabled_tag"))
        #expect(sentPrompt.contains("transparent background"))
        #expect(sentPrompt.contains("Text: HELLO"))
    }
}
