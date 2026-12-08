import Foundation
import Testing

@testable import NovelCore

struct ImagePayloadDecoderTests {
    private static let samplePNGBase64 =
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGNgAAIAAAUAAXpeqz8AAAAASUVORK5CYII="

    @Test("解码 ZIP 归档中的 PNG 图片")
    func decodesZipPayload() throws {
        let pngData = try #require(Data(base64Encoded: Self.samplePNGBase64))
        let zipData = try TestZipBuilder.build(entries: [
            (name: "image_0.png", data: pngData, method: 8)
        ])

        let images = try ImagePayloadDecoder.decodeImages(from: zipData)
        #expect(images.count == 1)
        #expect(images[0].data == pngData)
        #expect(images[0].format == .png)
    }

    @Test("解码官方 JSON Fixture 中的 Base64 图片与 seed")
    func decodesJSONFixturePayload() throws {
        let url = try #require(Bundle.module.url(forResource: "generate_image_response", withExtension: "json"))
        let jsonData = try Data(contentsOf: url)

        let images = try ImagePayloadDecoder.decodeImages(from: jsonData)
        #expect(images.count == 1)
        #expect(images[0].seed == 424_242)
        #expect(images[0].index == 0)
        #expect(images[0].format == .png)
    }

    @Test("兼容直接返回裸 PNG 与裸 WebP 字节的第三方服务")
    func decodesRawImageBytes() throws {
        let pngData = try #require(Data(base64Encoded: Self.samplePNGBase64))
        let pngImages = try ImagePayloadDecoder.decodeImages(from: pngData)
        #expect(pngImages == [GeneratedImage(data: pngData, index: 0, seed: nil, format: .png)])

        let fakeWebP = Data("RIFF\u{00}\u{00}\u{00}\u{00}WEBPVP8 ".utf8)
        let webpImages = try ImagePayloadDecoder.decodeImages(from: fakeWebP)
        #expect(webpImages == [GeneratedImage(data: fakeWebP, index: 0, seed: nil, format: .webp)])
    }

    @Test("空响应或无效内容抛出 invalidResponse")
    func rejectsInvalidPayloads() {
        #expect(throws: APIError.invalidResponse) {
            try ImagePayloadDecoder.decodeImages(from: Data())
        }
        #expect(throws: APIError.invalidResponse) {
            try ImagePayloadDecoder.decodeImages(from: Data("plain text".utf8))
        }
    }

    @Test("异构网关 JSON 兼容数字 status、error:false、单对象 data 与 FastAPI 数组型 detail 错误体")
    func decodesHeterogeneousRelayPayloadsAndErrorBodies() throws {
        let pngData = try #require(Data(base64Encoded: Self.samplePNGBase64))

        // 数字 status + error: false + 单对象 data.b64_json
        let b64Payload = Data(
            #"{"status":200,"error":false,"data":{"b64_json":"\#(Self.samplePNGBase64)"}}"#.utf8
        )
        let b64Images = try ImagePayloadDecoder.decodeImages(from: b64Payload)
        #expect(b64Images.count == 1)
        #expect(b64Images[0].data == pngData)

        // 数字 status + error: false + 对象 data.url
        let urlPayload = Data(
            #"{"status":200,"error":false,"data":{"url":"https://cdn.example.com/out.png"}}"#.utf8
        )
        let urls = ImagePayloadDecoder.extractRemoteImageURLs(from: urlPayload)
        #expect(urls?.map(\.absoluteString) == ["https://cdn.example.com/out.png"])

        // FastAPI 422 数组型 detail 与嵌套 error 对象都能被 APIError 容错提取
        let fastAPIError = Data(#"{"detail":[{"loc":["body","width"],"msg":"Input should be a multiple of 64"}]}"#.utf8)
        #expect(
            APIError.from(status: 422, body: fastAPIError)
                == .http(status: 422, message: "Input should be a multiple of 64")
        )
        let nestedError = Data(#"{"error":{"message":"Quota exceeded"},"data":{"code":402}}"#.utf8)
        #expect(
            APIError.from(status: 402, body: nestedError)
                == .insufficientCredits(message: "Quota exceeded")
        )
    }
}
