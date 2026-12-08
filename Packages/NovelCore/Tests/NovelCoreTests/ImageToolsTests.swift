import Foundation
import Synchronization
import Testing

@testable import NovelCore

private final class ToolsStubHTTPClient: HTTPClient {
    private let handler: @Sendable (URLRequest) throws -> (Data, Int)
    private let requests = Mutex<[URLRequest]>([])

    init(handler: @escaping @Sendable (URLRequest) throws -> (Data, Int)) {
        self.handler = handler
    }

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
}

struct ImageToolsTests {
    private static let samplePNGBase64 =
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGNgAAIAAAUAAXpeqz8AAAAASUVORK5CYII="

    @Test("Director 工具组装 emotion 请求并解码 ZIP 响应")
    func augmentsImageWithDirectorTool() async throws {
        let pngData = try #require(Data(base64Encoded: Self.samplePNGBase64))
        let zipData = try TestZipBuilder.build(entries: [
            (name: "augmented.png", data: pngData, method: 8)
        ])

        let http = ToolsStubHTTPClient { _ in (zipData, 201) }
        let client = APIClient(server: .official, token: "pst-test", http: http)

        let requestModel = AugmentImageRequest.emotion(
            .happy,
            intensityReduction: 2,
            width: 832,
            height: 1216,
            imageData: pngData
        )
        let results = try await client.augmentImage(requestModel)

        #expect(results.count == 1)
        #expect(results[0].data == pngData)
        let sentBody = try #require(http.lastRequest?.httpBody)
        let decoded = try JSONDecoder().decode(AugmentImageRequest.self, from: sentBody)
        #expect(decoded.reqType == .emotion)
        #expect(decoded.prompt == "happy;;")
        #expect(decoded.defry == 2)
        #expect(http.lastRequest?.url?.absoluteString == "https://image.novelai.net/ai/augment-image")
    }

    @Test("Vibe 编码接口透传二进制向量字节")
    func encodesVibeBinaryPayload() async throws {
        let pngData = try #require(Data(base64Encoded: Self.samplePNGBase64))
        let expectedBinary = Data([0xDE, 0xAD, 0xBE, 0xEF])

        let http = ToolsStubHTTPClient { _ in (expectedBinary, 201) }
        let client = APIClient(server: .official, token: "pst-test", http: http)

        let encoded = try await client.encodeVibe(
            EncodeVibeRequest(imageData: pngData, model: .v45Full, informationExtracted: 0.85)
        )

        #expect(encoded == expectedBinary)
        #expect(http.lastRequest?.url?.absoluteString == "https://image.novelai.net/ai/encode-vibe")
    }

    @Test("Upscale 接口支持 JSON 响应解码")
    func upscalesImageWithJSONResponse() async throws {
        let url = try #require(Bundle.module.url(forResource: "generate_image_response", withExtension: "json"))
        let jsonData = try Data(contentsOf: url)
        let pngData = try #require(Data(base64Encoded: Self.samplePNGBase64))

        let http = ToolsStubHTTPClient { _ in (jsonData, 200) }
        let client = APIClient(server: .official, token: "pst-test", http: http)

        let results = try await client.upscaleImage(
            UpscaleRequest(imageData: pngData, model: .v45Full, declaredBlurSigma: 0.38),
            acceptJSON: true
        )

        #expect(results.count == 1)
        #expect(results[0].format == .png)
        #expect(http.lastRequest?.url?.absoluteString == "https://image.novelai.net/ai/upscale")
        let sentBody = try #require(http.lastRequest?.httpBody)
        let decoded = try JSONDecoder().decode(UpscaleRequest.self, from: sentBody)
        #expect(decoded.model == .v5Full)
        #expect(decoded.declaredBlurSigma == 0.40)
    }

    @Test("Upscale 模型自动收敛至 V5 家族并吸附 declared_blur_sigma 合法档位")
    func normalizesUpscaleModelAndBlurSigma() throws {
        let pngData = try #require(Data(base64Encoded: Self.samplePNGBase64))
        #expect(UpscaleRequest(imageData: pngData).model == .v5Full)
        #expect(UpscaleRequest(imageData: pngData, model: .v5FullMedium).model == .v5Full)
        #expect(UpscaleRequest(imageData: pngData, model: .v5Curated).model == .v5Curated)
        #expect(
            UpscaleRequest(imageData: pngData, model: .custom("custom-upscaler")).model
                == .custom("custom-upscaler")
        )
        #expect(UpscaleRequest.nearestBlurSigma(to: 0.1) == 0.0)
        #expect(UpscaleRequest.nearestBlurSigma(to: 0.33) == 0.35)
        #expect(UpscaleRequest.nearestBlurSigma(to: 0.9) == 0.50)
    }

    @Test("Director Tools 支持表情补充词、defry 反向映射、declutter-keep-bubbles 与抠图 3 阶段标记")
    func supportsDirectorEmotionPromptDefryKeepBubblesAndBgRemovalVariants() async throws {
        let pngData = try #require(Data(base64Encoded: Self.samplePNGBase64))

        #expect(AugmentImageRequest.defry(fromEffectStrength: 5) == 0)
        #expect(AugmentImageRequest.defry(fromEffectStrength: 3) == 2)
        #expect(AugmentImageRequest.defry(fromEffectStrength: 0) == 5)

        let emotionWithPrompt = AugmentImageRequest.emotion(
            .happy,
            prompt: " blushing, gentle smile ",
            intensityReduction: AugmentImageRequest.defry(fromEffectStrength: 4),
            width: 832,
            height: 1216,
            imageData: pngData
        )
        #expect(emotionWithPrompt.prompt == "happy;;blushing, gentle smile")
        #expect(emotionWithPrompt.defry == 1)

        let keepBubbles = AugmentImageRequest(
            reqType: .declutterKeepBubbles,
            width: 832,
            height: 1216,
            imageData: pngData
        )
        let encodedKeepBubbles = try JSONEncoder().encode(keepBubbles)
        let keepBubblesJSON = try JSONSerialization.jsonObject(with: encodedKeepBubbles) as? [String: Any]
        #expect(keepBubblesJSON?["req_type"] as? String == "declutter-keep-bubbles")

        let bgZip = try TestZipBuilder.build(entries: [
            (name: "0_masked.png", data: pngData, method: 8),
            (name: "1_generated.png", data: pngData, method: 8),
            (name: "2_blend.png", data: pngData, method: 8),
        ])
        let http = ToolsStubHTTPClient { _ in (bgZip, 200) }
        let client = APIClient(server: .official, token: "pst-test", http: http)
        let bgResults = try await client.augmentImage(
            AugmentImageRequest(reqType: .backgroundRemoval, width: 832, height: 1216, imageData: pngData)
        )
        #expect(bgResults.count == 3)
        #expect(bgResults.map(\.variant) == [.masked, .generated, .blend])
    }
}
